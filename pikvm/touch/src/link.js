// Connection to kvmd: websocket for state and input, HTTP for actions.
import {encode, merge, ports, streamLost} from "./protocol.js";

const PING = 1000, MAX_MISSED = 8, RETRY = 1500;
const WEBKIT = /AppleWebKit/.test(navigator.userAgent) && !window.chrome;

export class Link {
  status = "connecting"; // connecting, on, login
  state = {};
  switching = null; // the port we asked for
  upload = null;
  streamSrc = null;
  version = 0;
  #subs = new Set(); #ws = null; #timer = 0; #ping = 0; #missed = 0;
  #down = new Set(); #buttons = new Set(); #move = null; #raf = 0;
  #settle = 0; #settled = true; #stale = 0; #port = null;
  #streamKey = ""; #streamTimer = 0; #seen = false;

  subscribe = f => { this.#subs.add(f); return () => this.#subs.delete(f); };
  #emit() { this.version++; for (const f of this.#subs) f(); }

  start() {
    document.addEventListener("visibilitychange", () => document.hidden ? this.#pause() : this.connect());
    window.addEventListener("pagehide", () => this.#pause());
    window.addEventListener("pageshow", () => this.connect());
    window.addEventListener("blur", () => this.releaseAll());
    this.connect();
  }

  // ===== Session

  async connect() {
    if (this.#ws || document.hidden) return;
    clearTimeout(this.#timer);
    const ws = this.#ws = {}; // Reserves the slot while we check the login
    let code = 0;
    try { code = (await fetch("/api/auth/check", {cache: "no-store"})).status; } catch { /* Offline */ }
    if (this.#ws !== ws) return;
    if (code === 401 || code === 403) return this.#logout();
    if (code !== 200) return this.#lost();
    this.#open();
  }

  #open() {
    const ws = this.#ws = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/api/ws?stream=1`);
    const mine = f => ev => { if (this.#ws === ws) f(ev); };
    ws.binaryType = "arraybuffer";
    ws.onopen = mine(() => {
      this.status = "on"; this.#missed = 0; this.#expectVideo();
      this.#ping = setInterval(() => ++this.#missed > MAX_MISSED ? this.#lost() : ws.send(new Uint8Array([0])), PING);
      this.#emit();
    });
    ws.onmessage = mine(ev => {
      this.#missed = 0;
      if (typeof ev.data !== "string") return;
      const {event_type: type, event} = JSON.parse(ev.data);
      if (!event || !["gpio", "hid", "msd", "streamer"].includes(type)) return;
      this.state = {...this.state, [type]: merge(this.state[type], type, event)};
      if (type === "streamer") this.#checkStream();
      if (type === "gpio") this.#checkPort();
      this.#emit();
    });
    ws.onclose = ws.onerror = mine(() => this.#lost());
  }

  #close() {
    clearInterval(this.#ping); clearTimeout(this.#streamTimer); clearTimeout(this.#settle); clearTimeout(this.#stale); this.#stale = 0; cancelAnimationFrame(this.#raf);
    const ws = this.#ws; this.#ws = null;
    if (ws?.close) ws.close();
    // kvmd releases everything we held when the socket closes
    this.#down.clear(); this.#buttons.clear(); this.#move = null; this.#raf = 0; this.#streamTimer = 0;
    this.state = {}; this.streamSrc = null;
  }
  #pause() { this.releaseAll(); this.#close(); this.status = "connecting"; this.#emit(); }
  #lost() { this.#close(); this.status = "connecting"; this.#timer = setTimeout(() => this.connect(), RETRY); this.#emit(); }
  #logout() { this.#close(); this.status = "login"; this.#emit(); }

  async login(user, passwd) {
    let r;
    try { r = await fetch("/api/auth/login", {method: "POST", body: new URLSearchParams({user, passwd, expire: 0})}); }
    catch { return "Can't reach the PiKVM. Check your connection."; }
    if (r.status === 403) return "Wrong username or password.";
    if (!r.ok) return "The username or password has unsupported characters.";
    this.status = "connecting"; this.#emit(); this.connect();
    return null;
  }
  async logout() { await this.post("auth/logout"); this.#logout(); }

  // Resolves to an error message, or null
  async post(path, params = {}, body) {
    try {
      const r = await fetch(`/api/${path}?${new URLSearchParams(params)}`, {method: "POST", body});
      if (r.ok) return null;
      if (r.status === 401) { this.#logout(); return "Log in again."; }
      return (await r.json().catch(() => null))?.result?.error_msg ?? `The PiKVM returned an error (${r.status}).`;
    } catch { return "Can't reach the PiKVM. Check your connection."; }
  }

  // ===== Video

  #checkStream() {
    const s = this.state.streamer?.streamer;
    if (!s) { this.streamSrc = null; return; }
    if (!this.streamSrc) return this.#playStream();
    const lost = streamLost(s, this.#streamKey, document.cookie);
    if (lost === false) this.#seen = true;
    if (lost && this.#seen) this.#playStream();
  }
  #playStream() {
    this.#seen = false;
    this.#streamKey = Math.random().toString(36).slice(2);
    this.streamSrc = `/streamer/stream?key=${this.#streamKey}&${WEBKIT ? "dual_final_frames" : "advance_headers"}=1`;
  }
  streamError() {
    if (this.#streamTimer) return;
    this.#streamTimer = setTimeout(() => { this.#streamTimer = 0; if (this.state.streamer?.streamer) { this.#playStream(); this.#emit(); } }, 1000);
  }
  #checkPort() {
    const {current} = this.ports;
    if (current === null || current === this.#port) return;
    if (this.#port !== null) {
      // The last frame of the old host must not appear under the new name
      clearTimeout(this.#stale); this.#stale = setTimeout(() => { this.#stale = 0; this.#emit(); }, 2000);
      this.#expectVideo();
    }
    this.#port = current;
  }
  // The picture takes a few seconds to appear, only then is it missing
  #expectVideo() {
    clearTimeout(this.#settle); this.#settled = false;
    this.#settle = setTimeout(() => { this.#settled = true; this.#emit(); }, 6000);
  }
  get video() {
    const src = this.state.streamer?.streamer?.source;
    const online = !!src?.online && !!this.streamSrc && !this.#stale;
    return {online, starting: !online && !this.#settled, width: src?.resolution.width || 640, height: src?.resolution.height || 480};
  }

  // ===== Switch

  get ports() { return ports(this.state.gpio); }
  // Never send input unless the switch has told us which host gets it
  get ready() { return this.status === "on" && !this.switching && this.ports.current !== null; }

  async select(port) {
    this.releaseAll();
    this.switching = port.n; this.#emit();
    const error = await this.post("gpio/pulse", {channel: port.channel, wait: 1});
    this.switching = null; this.#emit();
    return error;
  }

  // ===== Input

  #send(type, ev) { if (this.#ws?.readyState === 1) this.#ws.send(encode(type, ev)); }
  key(key, state) {
    if (state ? !this.ready : !this.#down.has(key)) return;
    state ? this.#down.add(key) : this.#down.delete(key);
    this.#send("key", {key, state});
  }
  button(button, state) {
    if (state ? !this.ready : !this.#buttons.has(button)) return;
    this.#flushMove();
    state ? this.#buttons.add(button) : this.#buttons.delete(button);
    this.#send("mouse_button", {button, state});
  }
  wheel(y) { if (this.ready) this.#send("mouse_wheel", {x: 0, y}); }
  get absolute() { return this.state.hid?.mouse?.absolute !== false; }
  // One move per frame is all the host can show
  moveTo(x, y) { this.#plan("mouse_move", {x: Math.round(x * 65535 - 32768), y: Math.round(y * 65535 - 32768)}); }
  moveBy(dx, dy) {
    const old = this.#move?.type === "mouse_relative" ? this.#move.ev : {x: 0, y: 0};
    this.#plan("mouse_relative", {x: old.x + dx, y: old.y + dy});
  }
  #plan(type, ev) {
    if (!this.ready) return;
    this.#move = {type, ev};
    this.#raf ||= requestAnimationFrame(() => this.#flushMove());
  }
  #flushMove() {
    cancelAnimationFrame(this.#raf); this.#raf = 0;
    const m = this.#move; this.#move = null;
    if (m && this.ready) this.#send(m.type, {x: Math.trunc(m.ev.x), y: Math.trunc(m.ev.y)});
  }
  held(key) { return this.#down.has(key); }
  releaseAll() {
    if (!this.#down.size && !this.#buttons.size) return;
    for (const k of [...this.#down]) this.key(k, false);
    for (const b of [...this.#buttons]) this.button(b, false);
    this.#emit();
  }
  changed() { this.#emit(); }

  // ===== Drive

  async connectImage(name) {
    return await this.post("msd/set_params", {image: name, guess: 1, rw: 0}) ?? await this.post("msd/set_connected", {connected: 1});
  }
  uploadImage(file) {
    return new Promise(done => {
      const x = new XMLHttpRequest();
      const end = error => { this.upload = null; this.#emit(); done(error); };
      this.upload = {name: file.name, part: 0, cancel: () => x.abort()}; this.#emit();
      x.upload.onprogress = e => { this.upload = {...this.upload, part: e.loaded / e.total}; this.#emit(); };
      x.onload = () => {
        let msg = null;
        if (x.status !== 200) try { msg = JSON.parse(x.responseText).result.error_msg; } catch { msg = `The upload failed (${x.status}).`; }
        end(msg);
      };
      x.onerror = () => end("The upload was interrupted. Try again."); x.onabort = () => end("Upload cancelled.");
      x.open("POST", `/api/msd/write?${new URLSearchParams({image: file.name, remove_incomplete: 1})}`);
      x.send(file);
    });
  }
}
