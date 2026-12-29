"use strict";
const $ = (selector) => document.querySelector(selector);
const icons = { keep: '<svg viewBox="0 0 24 24"><path d="M5 13l5 5L19 7"/></svg>', reject: '<svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg>' };
const names = { keep: "Behalten", reject: "Abgelehnt", undecided: "Offen" };
let photos = [], shown = [], index = 0, isBusy = false;

async function send(path, body) {
  return fetch(path, { method: "POST", headers: { "X-FramIQ": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });
}

// Says what is wrong.
function problem(answer, wrong) {
  if (answer?.status === 401) return wrong;
  if (answer?.status !== 429) return "Die Fotos sind gerade nicht erreichbar. Bitte versuche es später noch einmal.";
  const wait = Math.ceil((answer.headers.get("Retry-After") || 0) / 60);
  return `Zu viele Versuche. Bitte ${wait === 1 ? "eine Minute" : wait + " Minuten"} warten.`;
}

async function load() {
  const answer = await fetch("/api/photos").catch(() => null), needsCode = answer?.status === 401;
  $("#login").hidden = !needsCode;
  $("#app").hidden = !answer?.ok;
  $("#problem").hidden = needsCode || answer?.ok;
  if (needsCode) { $("#code").focus(); return; }
  if (!answer?.ok) { $("#problem").textContent = problem(answer); return; }
  photos = await answer.json();
  draw();
}

function draw() {
  const filter = $("#filter").value;
  shown = photos.filter((photo) => filter === "all" || photo.verdict === filter);
  $("#empty").hidden = shown.length > 0;
  $("#grid").replaceChildren(...shown.map((photo, position) => {
    const cell = document.createElement("button"), image = new Image();
    cell.className = "cell" + (photo.verdict === "reject" ? " rejected" : "");
    cell.setAttribute("aria-label", `Foto ${position + 1}, ${names[photo.verdict]}`);
    image.loading = "lazy"; image.alt = ""; image.src = `/api/photos/${photo.id}/small`;
    cell.append(image);
    if (icons[photo.verdict]) {
      const mark = document.createElement("span");
      mark.className = "mark " + photo.verdict; mark.innerHTML = icons[photo.verdict];
      cell.append(mark);
    }
    cell.onclick = () => open(position);
    return cell;
  }));
}

function open(position) {
  index = position;
  const photo = shown[index];
  $("#viewer").hidden = false;
  document.body.style.overflow = "hidden";
  const image = $("#photo");
  image.className = ""; image.style.transform = ""; image.style.opacity = "";
  image.src = `/api/photos/${photo.id}/large`;
  image.alt = `Foto ${index + 1}`;
  $("#position").textContent = `${index + 1} von ${shown.length}`;
  update();
  // The next photo is ready before the swipe ends.
  if (shown[index + 1]) new Image().src = `/api/photos/${shown[index + 1].id}/large`;
}

function update() {
  const photo = shown[index];
  $(".bar .keep").setAttribute("aria-pressed", photo.verdict === "keep");
  $(".bar .reject").setAttribute("aria-pressed", photo.verdict === "reject");
  document.querySelectorAll(".stars button").forEach((star, i) => star.setAttribute("aria-pressed", i < photo.stars));
}

function close() { $("#viewer").hidden = true; document.body.style.overflow = ""; draw(); }

async function change(photo, values) {
  const before = { verdict: photo.verdict, stars: photo.stars };
  Object.assign(photo, values);
  let isSaved = false;
  try {
    const answer = await send(`/api/photos/${photo.id}`, values);
    isSaved = answer.ok;
    if (answer.status === 401) { close(); load(); }
  } catch {}
  if (!isSaved) { Object.assign(photo, before); alert("Das wurde nicht gespeichert. Ist der Mac noch erreichbar?"); }
  return isSaved;
}

async function decide(verdict) {
  if (isBusy) return;
  isBusy = true;
  const image = $("#photo"), direction = verdict === "keep" ? 1 : -1;
  image.className = "moving"; image.style.transform = `translateX(${direction * 110}%)`; image.style.opacity = "0";
  const saved = change(shown[index], { verdict });
  await new Promise((done) => setTimeout(done, 180));
  hints(0);
  if (!(await saved)) { image.style.transform = ""; image.style.opacity = ""; update(); }
  else if (index + 1 < shown.length) open(index + 1);
  else close();
  isBusy = false;
}

function hints(distance) {
  $(".hint.keep").style.opacity = Math.min(Math.max(distance / 90, 0), 1);
  $(".hint.reject").style.opacity = Math.min(Math.max(-distance / 90, 0), 1);
}

let start = null;
const stage = $(".stage");
stage.addEventListener("pointerdown", (event) => { if (event.isPrimary && !isBusy) { start = event.clientX; stage.setPointerCapture(event.pointerId); $("#photo").className = ""; } });
stage.addEventListener("pointermove", (event) => {
  if (start === null) return;
  const distance = event.clientX - start;
  $("#photo").style.transform = `translateX(${distance}px) rotate(${distance / 40}deg)`;
  hints(distance);
});
function release(event) {
  if (start === null) return;
  const distance = event.type === "pointerup" ? event.clientX - start : 0;
  start = null;
  if (Math.abs(distance) > 90) return decide(distance > 0 ? "keep" : "reject");
  $("#photo").className = "moving"; $("#photo").style.transform = "";
  hints(0);
}
stage.addEventListener("pointerup", release);
stage.addEventListener("pointercancel", release);

for (let star = 1; star <= 5; star++) {
  const button = document.createElement("button");
  button.innerHTML = '<svg viewBox="0 0 24 24"><path d="M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.9-5.2-2.8-5.2 2.8 1-5.9L3.5 9.7l5.9-.8z"/></svg>';
  button.setAttribute("aria-label", `${star} Sterne`);
  button.onclick = async () => { const photo = shown[index]; const saved = change(photo, { stars: photo.stars === star ? 0 : star }); update(); await saved; update(); };
  $(".stars").append(button);
}
$(".bar .keep").onclick = () => decide("keep");
$(".bar .reject").onclick = () => decide("reject");
$("#close").onclick = close;
$("#filter").onchange = draw;
document.addEventListener("keydown", (event) => {
  if ($("#viewer").hidden) return;
  if (event.key === "Escape") close();
  if (event.key === "ArrowUp") decide("keep");
  if (event.key === "ArrowDown") decide("reject");
  if (event.key === "ArrowRight" && index + 1 < shown.length) open(index + 1);
  if (event.key === "ArrowLeft" && index > 0) open(index - 1);
});
$("#login form").onsubmit = async (event) => {
  event.preventDefault();
  const answer = await send("/api/login", { code: $("#code").value }).catch(() => null);
  $(".error").textContent = answer?.ok ? "" : problem(answer, "Der Code stimmt nicht.");
  if (answer?.ok) return load();
};
load();
