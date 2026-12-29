"use strict";
// Runs from the server or, with `GALLERY` from photos.js, from a folder without any server.
const $ = (selector) => document.querySelector(selector);
const heart = '<svg viewBox="0 0 24 24"><path d="M12 20S4 15 4 9.2A4.2 4.2 0 0 1 12 7a4.2 4.2 0 0 1 8 2.2C20 15 12 20 12 20z"/></svg>';
const offline = typeof GALLERY === "undefined" ? null : GALLERY;
const base = location.pathname.replace(/\/$/, "");
let photos = [], shown = [], index = 0;

const send = (path, body) => fetch(path, { method: "POST", keepalive: true, headers: { "X-FramIQ": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });
const picture = (photo, size) => offline ? `${size}/${photo.id}.jpg` : `${base}/api/photos/${photo.id}/${size}`;
const storageKey = offline && `framiq-${offline.id}`;

// Says what is wrong. Behind a tunnel, a sleeping Mac answers with 502 or 530.
function problem(answer, wrong) {
  if (answer?.status === 401) return wrong;
  if (answer?.status === 404) return "Dieser Link ist nicht mehr gültig.";
  if (answer?.status !== 429) return "Die Fotos sind gerade nicht erreichbar. Bitte versuche es später noch einmal.";
  const wait = Math.ceil((answer.headers.get("Retry-After") || 0) / 60);
  return `Zu viele Versuche. Bitte ${wait === 1 ? "eine Minute" : wait + " Minuten"} warten.`;
}

async function load() {
  let gallery = offline;
  if (offline) {
    let saved = {};
    try { saved = JSON.parse(localStorage.getItem(storageKey)) || {}; } catch {}
    for (const photo of gallery.photos) Object.assign(photo, { isLiked: false, comment: "" }, saved[photo.id]);
  } else {
    const answer = await fetch(`${base}/api/photos`).catch(() => null);
    if (!answer?.ok) {
      const needsPIN = answer?.status === 401;
      $("#app").hidden = true; $("#login").hidden = !needsPIN; $("#problem").hidden = needsPIN;
      if (needsPIN) $("#pin").focus(); else $("#problem").textContent = problem(answer);
      return;
    }
    gallery = await answer.json();
  }
  photos = gallery.photos;
  document.title = $("h1").textContent = gallery.title;
  $("#login").hidden = $("#problem").hidden = true; $("#app").hidden = false; $("#save").hidden = !offline;
  draw();
}

async function save(photo, values) {
  const before = { isLiked: photo.isLiked, comment: photo.comment };
  Object.assign(photo, values);
  try {
    if (offline) {
      localStorage.setItem(storageKey, JSON.stringify(Object.fromEntries(photos.map((p) => [p.id, { isLiked: p.isLiked, comment: p.comment }]))));
      return;
    }
    const answer = await send(`${base}/api/photos/${photo.id}`, { isLiked: photo.isLiked, comment: photo.comment });
    if (answer.ok) return;
    if (answer.status === 401) { close(); return load(); }
  } catch { if (offline) return; }
  Object.assign(photo, before);
  update();
  alert("Das wurde nicht gespeichert. Bitte versuche es später noch einmal.");
}

function draw() {
  shown = photos.filter((photo) => $("#filter").value === "all" || photo.isLiked);
  $("#empty").hidden = shown.length > 0;
  $("#grid").replaceChildren(...shown.map((photo, position) => {
    const cell = document.createElement("button"), image = new Image();
    cell.className = "cell";
    cell.setAttribute("aria-label", `Foto ${position + 1}${photo.isLiked ? ", ausgewählt" : ""}`);
    image.loading = "lazy"; image.alt = ""; image.src = picture(photo, "small");
    cell.append(image);
    if (photo.isLiked) {
      const mark = document.createElement("span");
      mark.className = "mark like"; mark.innerHTML = heart;
      cell.append(mark);
    }
    cell.onclick = () => open(position);
    return cell;
  }));
}

function open(position) {
  index = position;
  $("#viewer").hidden = false;
  document.body.style.overflow = "hidden";
  $("#photo").className = ""; $("#photo").style.transform = "";
  $("#photo").src = picture(shown[index], "large");
  $("#photo").alt = `Foto ${index + 1}`;
  $("#position").textContent = `${index + 1} von ${shown.length}`;
  $("#comment").value = shown[index].comment;
  update();
  if (shown[index + 1]) new Image().src = picture(shown[index + 1], "large");
}
function update() { $(".bar .like").setAttribute("aria-pressed", shown[index].isLiked); }
let typing;
function keepComment() {
  clearTimeout(typing);
  const photo = shown[index], comment = $("#comment").value.trim();
  if (photo && comment !== photo.comment) save(photo, { comment });
}
function step(offset) { if (shown[index + offset]) { keepComment(); open(index + offset); } }
function close() { keepComment(); $("#viewer").hidden = true; document.body.style.overflow = ""; draw(); }

let start = null;
const stage = $(".stage");
stage.addEventListener("pointerdown", (event) => { if (event.isPrimary) { start = event.clientX; stage.setPointerCapture(event.pointerId); $("#photo").className = ""; } });
stage.addEventListener("pointermove", (event) => { if (start !== null) $("#photo").style.transform = `translateX(${event.clientX - start}px)`; });
function release(event) {
  if (start === null) return;
  const distance = event.type === "pointerup" ? event.clientX - start : 0;
  start = null;
  $("#photo").className = "moving"; $("#photo").style.transform = "";
  if (Math.abs(distance) > 60) step(distance < 0 ? 1 : -1);
}
stage.addEventListener("pointerup", release);
stage.addEventListener("pointercancel", release);

$(".bar .like").onclick = () => { save(shown[index], { isLiked: !shown[index].isLiked }); update(); };
$("#comment").onblur = keepComment;
$("#comment").oninput = () => { clearTimeout(typing); typing = setTimeout(keepComment, 700); };
// Closing the page right after typing must not lose the comment.
addEventListener("pagehide", () => { if (!$("#viewer").hidden) keepComment(); });
$("#close").onclick = close;
$("#filter").onchange = draw;
$("#save").onclick = () => {
  const picks = photos.filter((photo) => photo.isLiked || photo.comment).map(({ id, isLiked, comment }) => ({ id, isLiked, comment }));
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob([JSON.stringify({ gallery: offline.id, picks }, null, 2)], { type: "application/json" }));
  link.download = "Auswahl.json";
  link.click();
};
document.addEventListener("keydown", (event) => {
  if ($("#viewer").hidden || event.target.id === "comment") return;
  if (event.key === "Escape") close();
  if (event.key === "ArrowRight") step(1);
  if (event.key === "ArrowLeft") step(-1);
});
$("#login form").onsubmit = async (event) => {
  event.preventDefault();
  const answer = await send(`${base}/api/login`, { pin: $("#pin").value }).catch(() => null);
  $(".error").textContent = answer?.ok ? "" : problem(answer, "Die PIN stimmt nicht.");
  if (answer?.ok) return load();
};
load();
