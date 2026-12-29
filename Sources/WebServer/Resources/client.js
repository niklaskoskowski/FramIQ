"use strict";
// Runs from the server or, with `GALLERY` from photos.js, from a folder without any server.
const $ = (selector) => document.querySelector(selector);
const heart = '<svg viewBox="0 0 24 24"><path d="M12 20S4 15 4 9.2A4.2 4.2 0 0 1 12 7a4.2 4.2 0 0 1 8 2.2C20 15 12 20 12 20z"/></svg>';
const offline = typeof GALLERY === "undefined" ? null : GALLERY;
// A PHP endpoint has its own addresses and says so in the page.
const api = document.querySelector("meta[name=framiq-api]")?.content ?? location.pathname.replace(/\/$/, "") + "/api/";
let gallery = null, photos = [], shown = [], index = 0;

const texts = {
  de: {
    open: "Fotos ansehen", filter: "Filter", all: "Alle Fotos", liked: "Meine Auswahl", albums: "Alben", people: "Personen", more: "Weitere Fotos", download: "Herunterladen", downloadOne: "Dieses Foto herunterladen",
    save: "Auswahl sichern", empty: "Noch nichts ausgewählt", photo: "Foto", close: "Schließen", comment: "Kommentar", like: "Auswählen", chosen: "ausgewählt", cancel: "Abbrechen", downloadPIN: "PIN für Downloads",
    of: (a, b) => `${a} von ${b}`, wrong: "Die PIN stimmt nicht.", gone: "Dieser Link ist nicht mehr gültig.", unreachable: "Die Fotos sind gerade nicht erreichbar. Bitte versuche es später noch einmal.",
    wait: (n) => `Zu viele Versuche. Bitte ${n === 1 ? "eine Minute" : n + " Minuten"} warten.`, unsaved: "Das wurde nicht gespeichert. Bitte versuche es später noch einmal.",
    failed: "Der Download hat nicht geklappt. Bitte versuche es später noch einmal.", limit: (n) => n < 1 ? "Du hast alle erlaubten Fotos heruntergeladen." : `Du kannst noch ${n === 1 ? "ein Foto" : n + " Fotos"} herunterladen. Öffne das Foto, das du haben möchtest.`,
  },
  en: {
    open: "View photos", filter: "Filter", all: "All photos", liked: "My selection", albums: "Albums", people: "People", more: "More photos", download: "Download", downloadOne: "Download this photo",
    save: "Save selection", empty: "Nothing selected yet", photo: "Photo", close: "Close", comment: "Comment", like: "Select", chosen: "selected", cancel: "Cancel", downloadPIN: "Download PIN",
    of: (a, b) => `${a} of ${b}`, wrong: "This PIN is not correct.", gone: "This link is no longer valid.", unreachable: "The photos cannot be reached right now. Please try again later.",
    wait: (n) => `Too many attempts. Please wait ${n === 1 ? "one minute" : n + " minutes"}.`, unsaved: "This was not saved. Please try again later.",
    failed: "The download did not work. Please try again later.", limit: (n) => n < 1 ? "You have downloaded all the photos you may." : `You can download ${n === 1 ? "one more photo" : n + " more photos"}. Open the photo you want.`,
  },
};
document.documentElement.lang ||= navigator.language.startsWith("de") ? "de" : "en";
const text = texts[document.documentElement.lang] ?? texts.en;
for (const element of document.querySelectorAll("[data-text]")) element.textContent = text[element.dataset.text];
for (const element of document.querySelectorAll("[data-label]")) element.setAttribute("aria-label", text[element.dataset.label]);
$("#comment").placeholder = text.comment; $("#comment").setAttribute("aria-label", text.comment);

const send = (path, body) => fetch(path, { method: "POST", keepalive: true, headers: { "X-FramIQ": "1", "Content-Type": "application/json" }, body: JSON.stringify(body) });
const picture = (photo, size) => offline ? `${size}/${photo.id}.jpg` : `${api}photos/${photo.id}/${size}`;
const storageKey = offline && `framiq-${offline.id}`;

// Says what is wrong. Behind a tunnel, a sleeping Mac answers with 502 or 530.
function problem(answer, wrong) {
  if (answer?.status === 401) return wrong;
  if (answer?.status === 404) return text.gone;
  if (answer?.status !== 429) return text.unreachable;
  return text.wait(Math.max(1, Math.ceil((answer.headers.get("Retry-After") || 0) / 60)));
}

async function load() {
  gallery = offline;
  if (offline) {
    let saved = {};
    try { saved = JSON.parse(localStorage.getItem(storageKey)) || {}; } catch {}
    for (const photo of gallery.photos) Object.assign(photo, { isLiked: false, comment: "" }, saved[photo.id]);
  } else {
    const answer = await fetch(`${api}photos`).catch(() => null);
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
  if (/^[0-9a-f]{6}$/.test(gallery.accent ?? "")) {
    const [r, g, b] = [0, 2, 4].map((i) => (parseInt(gallery.accent.slice(i, i + 2), 16) / 255) ** 2.2);
    document.documentElement.style.setProperty("--tint", "#" + gallery.accent);
    // Text on the color stays readable.
    document.documentElement.style.setProperty("--on-tint", 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.4 ? "#000" : "#fff");
  }
  $("#logo").hidden = !gallery.hasLogo;
  if (gallery.hasLogo) $("#logo").src = offline ? "logo.png" : `${api}logo`;
  const cover = photos.find((photo) => photo.id === gallery.cover);
  $("#cover").hidden = !cover;
  if (cover) { $("#cover img").src = picture(cover, "large"); $("#cover").append($("h1")); }
  document.body.classList.toggle("guest", gallery.role === "guest");
  const choices = [["all", text.all], ...(gallery.role === "guest" ? [] : [["liked", text.liked]])].map(([value, title]) => new Option(title, value));
  for (const [kind, label] of [["albums", text.albums], ["people", text.people]]) {
    // Galleries from before may not know people yet.
    if (!gallery[kind]?.length) continue;
    const group = document.createElement("optgroup");
    group.label = label;
    group.append(...gallery[kind].map((album, i) => new Option(album.title, `${kind} ${i}`)));
    choices.push(group);
  }
  const chosen = $("#filter").value;
  $("#filter").replaceChildren(...choices);
  if (chosen) $("#filter").value = chosen;
  $("#filter").hidden = $("#filter").length < 2;
  // In a folder the photos are already there as files.
  $("#download").hidden = !gallery.downloads || !!offline; $("#keep").hidden = !gallery.downloads;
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
    const answer = await send(`${api}photos/${photo.id}`, { isLiked: photo.isLiked, comment: photo.comment });
    if (answer.ok) return;
    if (answer.status === 401) { close(); return load(); }
  } catch { if (offline) return; }
  Object.assign(photo, before);
  update();
  alert(text.unsaved);
}

function draw() {
  const filter = $("#filter").value || "all", known = new Map(photos.map((photo) => [photo.id, photo])), listed = new Set();
  let parts = [{ photos }];
  if (filter === "liked") parts = [{ photos: photos.filter((photo) => photo.isLiked) }];
  else if (/^(albums|people) /.test(filter)) {
    const [kind, number] = filter.split(" ");
    parts = [{ photos: gallery[kind][number].photoIDs.map((id) => known.get(id)) }];
  }
  else if (gallery.albums.length) {
    // Every photo is shown once, in its first album.
    const first = (ids) => ids.filter((id) => !listed.has(id) && listed.add(id)).map((id) => known.get(id));
    parts = gallery.albums.map((album) => ({ title: album.title, photos: first(album.photoIDs) }));
    parts.push({ title: text.more, photos: first(photos.map((photo) => photo.id)) });
    parts = parts.filter((part) => part.photos.length);
  }
  shown = parts.flatMap((part) => part.photos);
  $("#empty").hidden = shown.length > 0;
  let position = 0;
  $("#grid").replaceChildren(...parts.flatMap((part) => {
    const grid = document.createElement("div");
    grid.className = "grid";
    grid.append(...part.photos.map((photo) => cell(photo, position++)));
    if (!part.title) return [grid];
    const title = document.createElement("h2");
    title.textContent = part.title;
    return [title, grid];
  }));
}

function cell(photo, position) {
  const cell = document.createElement("button"), image = new Image();
  cell.className = "cell";
  cell.setAttribute("aria-label", `${text.photo} ${position + 1}${photo.isLiked ? ", " + text.chosen : ""}`);
  image.loading = "lazy"; image.alt = ""; image.src = picture(photo, "small");
  cell.append(image);
  if (photo.isLiked) {
    const mark = document.createElement("span");
    mark.className = "mark like"; mark.innerHTML = heart;
    cell.append(mark);
  }
  cell.onclick = () => open(position);
  return cell;
}

function open(position) {
  index = position;
  $("#viewer").hidden = false;
  document.body.style.overflow = "hidden";
  $("#photo").className = ""; $("#photo").style.transform = "";
  $("#photo").src = picture(shown[index], "large");
  $("#photo").alt = `${text.photo} ${index + 1}`;
  $("#position").textContent = text.of(index + 1, shown.length);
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

// MARK: Downloads

/// Photos are numbered as in the whole gallery, so names stay the same in every album.
const fileName = (photo) => offline ? offline.files[photo.id] : `${plain(gallery.title)}-${String(photos.indexOf(photo) + 1).padStart(3, "0")}.jpg`;
const plain = (name) => name.replace(/[\\/:*?"<>|\u0000-\u001f]/g, "-").replace(/^\.+/, "").trim() || "Foto";
function offer(link, name) {
  const element = document.createElement("a");
  element.href = link; element.download = name;
  element.click();
  if (link.startsWith("blob:")) setTimeout(() => URL.revokeObjectURL(link), 60000);
}

/// Resolves to `true` once downloads are allowed.
function unlocked() {
  if (!gallery.downloads.needsPIN) return Promise.resolve(true);
  const dialog = $("#unlock");
  $("#code").value = ""; dialog.querySelector(".error").textContent = "";
  dialog.returnValue = "";
  dialog.showModal();
  return new Promise((done) => { dialog.onclose = () => done(dialog.returnValue === "ok"); });
}
$("#cancel").onclick = () => $("#unlock").close();
$("#unlock form").onsubmit = async (event) => {
  event.preventDefault();
  const answer = await send(`${api}unlock`, { pin: $("#code").value }).catch(() => null);
  if (answer?.ok) { gallery.downloads.needsPIN = false; return $("#unlock").close("ok"); }
  $("#unlock .error").textContent = problem(answer, text.wrong);
};

/// How many more photos may be downloaded.
async function left() {
  const answer = await fetch(`${api}photos`).then((answer) => answer.json()).catch(() => null);
  return answer?.downloads ? answer.downloads.limit - answer.downloads.used : 0;
}

async function fetched(photo) {
  const answer = await fetch(`${api}photos/${photo.id}/download`);
  if (answer.status === 409) throw new Error(text.limit(await left()));
  if (!answer.ok) throw new Error(text.failed);
  return new Uint8Array(await answer.arrayBuffer());
}

$("#keep").onclick = async () => {
  const photo = shown[index];
  if (offline) return offer("Fotos/" + encodeURIComponent(fileName(photo)), fileName(photo));
  if (!await unlocked()) return;
  $("#keep").disabled = true;
  try { offer(URL.createObjectURL(new Blob([await fetched(photo)], { type: "image/jpeg" })), fileName(photo)); } catch (error) { alert(error instanceof TypeError ? text.failed : error.message); }
  $("#keep").disabled = false;
};

$("#download").onclick = async () => {
  const wanted = shown, button = $("#download"), { limit } = gallery.downloads;
  if (!wanted.length || !await unlocked()) return;
  if (limit != null && wanted.length > limit) return alert(text.limit(await left()));
  button.disabled = true;
  let zip = new Zip(), number = 1;
  const finish = (isLast) => offer(URL.createObjectURL(zip.blob()), plain(gallery.title) + (isLast && number === 1 ? "" : `-${number}`) + ".zip");
  try {
    for (const [i, photo] of wanted.entries()) {
      button.textContent = text.of(i + 1, wanted.length);
      zip.add(fileName(photo), await fetched(photo));
      // Browsers cannot hold any amount of data.
      if (zip.size > 1.2e9 && i + 1 < wanted.length) { finish(false); zip = new Zip(); number++; }
    }
  } catch (error) { alert(error instanceof TypeError ? text.failed : error.message); }
  // What arrived before a problem is not lost.
  if (zip.size) finish(true);
  button.textContent = text.download;
  button.disabled = false;
};

/// A ZIP file without compression, which photos would not gain from.
class Zip {
  parts = []; entries = []; size = 0;
  static table = Uint32Array.from({ length: 256 }, (_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n; });
  static fields(...values) {
    const bytes = new DataView(new ArrayBuffer(values.reduce((sum, [length]) => sum + length, 0)));
    let at = 0;
    for (const [length, value] of values) { length === 2 ? bytes.setUint16(at, value, true) : bytes.setUint32(at, value, true); at += length; }
    return bytes;
  }
  add(name, data) {
    let crc = 0xffffffff;
    for (const byte of data) crc = Zip.table[(crc ^ byte) & 255] ^ (crc >>> 8);
    const title = new TextEncoder().encode(name);
    // Version, UTF-8 names, no compression, 1 January 2026.
    const common = [[2, 20], [2, 0x800], [2, 0], [2, 0], [2, 0x5c21], [4, (crc ^ 0xffffffff) >>> 0], [4, data.length], [4, data.length], [2, title.length], [2, 0]];
    this.entries.push(Zip.fields([4, 0x02014b50], [2, 20], ...common, [2, 0], [2, 0], [2, 0], [4, 0], [4, this.size]), title);
    this.parts.push(Zip.fields([4, 0x04034b50], ...common), title, new Blob([data]));
    this.size += 30 + title.length + data.length;
  }
  blob() {
    const count = this.entries.length / 2, length = this.entries.reduce((sum, part) => sum + part.byteLength, 0);
    return new Blob([...this.parts, ...this.entries, Zip.fields([4, 0x06054b50], [2, 0], [2, 0], [2, count], [2, count], [4, length], [4, this.size], [2, 0])], { type: "application/zip" });
  }
}

$("#save").onclick = () => {
  const picks = photos.filter((photo) => photo.isLiked || photo.comment).map(({ id, isLiked, comment }) => ({ id, isLiked, comment }));
  const link = document.createElement("a");
  link.href = URL.createObjectURL(new Blob([JSON.stringify({ gallery: offline.id, picks }, null, 2)], { type: "application/json" }));
  link.download = document.documentElement.lang === "de" ? "Auswahl.json" : "Selection.json";
  link.click();
};
document.addEventListener("keydown", (event) => {
  if ($("#viewer").hidden || $("#unlock").open || event.target.id === "comment") return;
  if (event.key === "Escape") close();
  if (event.key === "ArrowRight") step(1);
  if (event.key === "ArrowLeft") step(-1);
});
$("#login form").onsubmit = async (event) => {
  event.preventDefault();
  const answer = await send(`${api}login`, { pin: $("#pin").value }).catch(() => null);
  $("#login .error").textContent = answer?.ok ? "" : problem(answer, text.wrong);
  if (answer?.ok) return load();
};
load();
