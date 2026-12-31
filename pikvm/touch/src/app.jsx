import {useEffect, useReducer, useRef, useState, useSyncExternalStore} from "react";
import {createRoot} from "react-dom/client";
import {Link} from "./link.js";
import {charToKey} from "./keys.js";

const link = new Link();
const MODS = [["ControlLeft", "Ctrl"], ["AltLeft", "Alt"], ["ShiftLeft", "Shift"], ["MetaLeft", "Win"]];
const KEYS = [["Escape", "Esc"], ["Tab", "Tab"], ["Backspace", "Bksp"], ["Enter", "Enter"], ["Insert", "Ins"], ["Home", "Home"], ["PageUp", "PgUp"], ["PrintScreen", "PrtSc"], ["Delete", "Del"], ["End", "End"], ["PageDown", "PgDn"], ["ContextMenu", "Menu"]];
const COMBOS = [["Ctrl + C", ["ControlLeft", "KeyC"]], ["Alt + Tab", ["AltLeft", "Tab"]], ["Ctrl + Alt + F2", ["ControlLeft", "AltLeft", "F2"]]];
const TABS = ["Trackpad", "Keys", "Paste", "Drive", "More"];
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const noMenu = e => e.preventDefault();
const size = b => b >= 1e9 ? `${(b / 1e9).toFixed(1)} GB` : `${Math.max(1, Math.round(b / 1e6))} MB`;

// Press and hold, so that a stray tap can't switch or restart a host
function useHold(run, hint, off) {
  const [hold, setHold] = useState(false);
  const timer = useRef(0);
  useEffect(() => () => clearTimeout(timer.current), []);
  const start = () => { if (off || timer.current) return; setHold(true); timer.current = setTimeout(() => { timer.current = 0; setHold(false); run(); }, 550); };
  const stop = () => { if (!timer.current) return; clearTimeout(timer.current); timer.current = 0; setHold(false); hint(); };
  return [hold, {
    onPointerDown: start, onPointerUp: stop, onPointerLeave: stop, onPointerCancel: stop, onBlur: stop, onContextMenu: noMenu, onKeyUp: stop,
    onKeyDown: e => { if ((e.key === " " || e.key === "Enter")) { e.preventDefault(); if (!e.repeat) start(); } },
  }];
}

function PortKey({port, current, busy, locked, onSelect, say}) {
  const name = port.name || `port ${port.n}`;
  const [hold, bind] = useHold(() => onSelect(port), () => say(`Hold ${port.n} to switch to ${name}`), current || busy);
  return <button className={`port${current ? " on" : ""}${hold ? " hold" : ""}${locked ? " locked" : ""}`} aria-pressed={current} disabled={busy}
    aria-label={`Port ${port.n}${port.name ? `, ${port.name}` : ""}. Hold to switch`} {...bind}><i/><span>{port.n}</span></button>;
}

function HoldKey({label, run, say}) {
  const [hold, bind] = useHold(run, () => say(`Hold to send ${label}`), false);
  return <button className={`key holdkey${hold ? " hold" : ""}`} aria-label={`${label}. Hold to send`} {...bind}><i/><span>{label}</span></button>;
}

function Screen({cursor, view, setView, tap, video, planeRef}) {
  const pts = useRef(new Map), g = useRef({});
  const dist = () => { const [a, b] = [...pts.current.values()]; return Math.max(1, Math.hypot(a.x - b.x, a.y - b.y)); };
  const down = e => {
    e.currentTarget.setPointerCapture(e.pointerId); pts.current.set(e.pointerId, {x: e.clientX, y: e.clientY});
    if (pts.current.size === 1) g.current = {x: e.clientX, y: e.clientY, moved: false};
    if (pts.current.size === 2) { g.current.moved = true; g.current.d = dist(); g.current.z = view.z; }
  };
  const move = e => {
    const p = pts.current.get(e.pointerId); if (!p) return;
    const dx = e.clientX - p.x, dy = e.clientY - p.y; p.x = e.clientX; p.y = e.clientY;
    if (pts.current.size === 2) { const z = clamp(g.current.z * dist() / g.current.d, 1, 4); setView(v => ({...v, z})); return; }
    if (Math.hypot(e.clientX - g.current.x, e.clientY - g.current.y) > 8) g.current.moved = true;
    if (g.current.moved && view.z > 1) {
      const r = planeRef.current.getBoundingClientRect(), h = .5 / view.z;
      setView(v => ({...v, cx: clamp(v.cx - dx / r.width, h, 1 - h), cy: clamp(v.cy - dy / r.height, h, 1 - h)}));
    }
  };
  const up = e => {
    if (!pts.current.delete(e.pointerId) || pts.current.size || g.current.moved || e.type !== "pointerup") return;
    const r = planeRef.current.getBoundingClientRect();
    tap(clamp((e.clientX - r.left) / r.width, 0, 1), clamp((e.clientY - r.top) / r.height, 0, 1));
  };
  const h = .5 / view.z, cx = clamp(view.cx, h, 1 - h), cy = clamp(view.cy, h, 1 - h);
  return <div className="screen" style={{aspectRatio: `${video.width} / ${video.height}`}} onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onContextMenu={noMenu}>
    <div className="plane" ref={planeRef} style={{transform: `scale(${view.z}) translate(${(h - cx) * 100}%, ${(h - cy) * 100}%)`}}>
      {link.streamSrc && <img src={link.streamSrc} alt="Host screen" draggable="false" onError={() => link.streamError()}/>}
      <svg key={cursor.n} className="cursor" viewBox="0 0 12 18" style={{left: `${cursor.x * 100}%`, top: `${cursor.y * 100}%`, "--s": 1 / view.z}}><path d="M1 1v14l3.6-3.2L7 17l2.4-1L7 11h4.6z" fill="#fff" stroke="#000"/></svg>
    </div></div>;
}

function Trackpad({move, click}) {
  const pts = useRef(new Map), g = useRef({last: 0}), ref = useRef();
  const [label, setLabel] = useState("");
  const down = e => {
    e.currentTarget.setPointerCapture(e.pointerId); const s = g.current;
    if (!pts.current.size) Object.assign(s, {t: e.timeStamp, dist: 0, max: 0, acc: 0, second: e.timeStamp - s.last < 280, drag: false});
    pts.current.set(e.pointerId, {x: e.clientX, y: e.clientY}); s.max = Math.max(s.max, pts.current.size);
  };
  const mv = e => {
    const p = pts.current.get(e.pointerId); if (!p) return;
    const dx = e.clientX - p.x, dy = e.clientY - p.y, s = g.current; p.x = e.clientX; p.y = e.clientY; s.dist += Math.hypot(dx, dy);
    if (s.dist < 6) return;
    if (pts.current.size > 1) {
      s.acc += dy / pts.current.size; const n = Math.trunc(s.acc / 14);
      if (n) { s.acc -= n * 14; link.wheel(n); setLabel("Scrolling"); } return;
    }
    if (s.max > 1) return;
    if (s.second && !s.drag) { s.drag = true; link.button("left", true); setLabel("Dragging"); }
    const k = 1.1 + Math.min(1.6, Math.hypot(dx, dy) / 12); move(dx * k, dy * k);
  };
  const up = e => {
    if (!pts.current.delete(e.pointerId) || pts.current.size) return;
    const s = g.current; setLabel("");
    if (s.drag) { link.button("left", false); s.last = 0; return; }
    if (e.type === "pointerup" && s.dist < 8 && e.timeStamp - s.t < 300) { click(s.max > 1 ? "right" : "left"); s.last = s.max > 1 ? 0 : e.timeStamp; }
  };
  useEffect(() => {
    const el = ref.current, f = e => { e.preventDefault(); link.wheel(-Math.sign(e.deltaY) * 2); };
    el.addEventListener("wheel", f, {passive: false});
    return () => { el.removeEventListener("wheel", f); link.button("left", false); };
  }, []);
  return <div className="pad" ref={ref} onPointerDown={down} onPointerMove={mv} onPointerUp={up} onPointerCancel={up} onContextMenu={noMenu}>
    {label ? <b>{label}</b> : <ul><li>Tap to click</li><li>Tap with two fingers to right-click</li><li>Slide two fingers to scroll</li><li>Tap, then hold and slide to drag</li></ul>}</div>;
}

function MouseButton({name, label}) {
  const up = () => link.button(name, false);
  useEffect(() => up, []);
  return <button className="mouse" onPointerDown={e => { e.currentTarget.setPointerCapture(e.pointerId); link.button(name, true); }} onPointerUp={up} onPointerCancel={up} onContextMenu={noMenu}
    onKeyDown={e => { if (e.key === "Enter" && !e.repeat) { link.button(name, true); up(); } }}>{label}</button>;
}

function TypeField({type, press}) {
  const prev = useRef("");
  const clear = el => { el.value = ""; prev.current = ""; };
  const onInput = e => {
    const v = e.target.value, p = prev.current; let i = 0;
    while (i < v.length && i < p.length && v[i] === p[i]) i++;
    for (let k = p.length; k > i; k--) press("Backspace");
    type(v.slice(i)); prev.current = v;
    if (!e.nativeEvent.isComposing && v.length > 60) clear(e.target);
  };
  const onKeyDown = e => {
    if (e.nativeEvent.isComposing) return;
    if (["Enter", "Tab", "Escape", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(e.key)) { e.preventDefault(); press(e.key); clear(e.target); }
    else if (e.key === "Backspace" && !e.target.value) { e.preventDefault(); press("Backspace"); }
  };
  return <input className="field" onInput={onInput} onKeyDown={onKeyDown} onBlur={e => clear(e.target)} placeholder="Tap here to type on the host" aria-label="Type on the host" autoCapitalize="off" autoCorrect="off" autoComplete="off" spellCheck="false" enterKeyHint="enter"/>;
}

function Keys({say}) {
  const mods = MODS.map(m => m[0]).filter(k => link.held(k));
  const release = () => { mods.forEach(k => link.key(k, false)); if (mods.length) link.changed(); };
  const stroke = (k, shift) => { if (shift) link.key("ShiftLeft", true); link.key(k, true); link.key(k, false); if (shift) link.key("ShiftLeft", false); };
  const press = k => { stroke(k); release(); };
  const type = s => {
    let bad = 0;
    for (const c of s) { const k = charToKey(c); k ? stroke(k[0], k[1] && !mods.includes("ShiftLeft")) : bad++; }
    if (s) release();
    if (bad) say("That character can't be typed with a US keyboard layout");
  };
  const combo = ks => { release(); ks.forEach(k => link.key(k, true)); [...ks].reverse().forEach(k => link.key(k, false)); };
  return <div className="scroll"><TypeField type={type} press={press}/>
    <div className="row">{MODS.map(([k, l]) => <button key={k} className="key" aria-pressed={mods.includes(k)} onClick={() => { link.key(k, !link.held(k)); link.changed(); }}>{l}</button>)}</div>
    <div className="keys"><div className="grid4">{KEYS.map(([k, l]) => <button key={k} className="key" onClick={() => press(k)}>{l}</button>)}</div>
      <div className="arrows">{[["Up", "↑"], ["Left", "←"], ["Down", "↓"], ["Right", "→"]].map(([k, l]) => <button key={k} className={`key a${k}`} aria-label={`Arrow ${k.toLowerCase()}`} onClick={() => press(`Arrow${k}`)}>{l}</button>)}</div></div>
    <div className="row strip">{Array.from({length: 12}, (_, i) => <button key={i} className="key" onClick={() => press(`F${i + 1}`)}>F{i + 1}</button>)}</div>
    <div className="grid2"><HoldKey label="Ctrl + Alt + Del" say={say} run={() => combo(["ControlLeft", "AltLeft", "Delete"])}/>{COMBOS.map(([l, k]) => <button key={l} className="key" onClick={() => combo(k)}>{l}</button>)}</div></div>;
}

function Paste({host, say}) {
  const [text, setText] = useState(""), [busy, setBusy] = useState(false);
  const submit = async e => {
    e.preventDefault(); if (!link.ready) return;
    setBusy(true); link.releaseAll();
    const error = await link.post("hid/print", {limit: 0, slow: 1}, text);
    setBusy(false); say(error ?? `Typed on ${host}`); if (!error) setText("");
  };
  return <form className="scroll" onSubmit={submit}><label htmlFor="paste">Text to type on {host}</label>
    <textarea id="paste" value={text} onChange={e => setText(e.target.value)} rows="5" placeholder="Paste a command or password" autoCapitalize="off" autoCorrect="off" spellCheck="false"/>
    <button className="primary" disabled={!text || busy || !link.ready}>{busy ? "Typing" : "Type text"}</button><p className="note">A line break presses Enter. The host needs a US keyboard layout.</p></form>;
}

function Drive({host, say}) {
  const [busy, setBusy] = useState(false), [sure, setSure] = useState(null), file = useRef();
  const msd = link.state.msd, st = msd?.storage, up = link.upload;
  const act = async f => { setBusy(true); const error = await f(); setBusy(false); if (error) say(error); };
  if (!msd?.online || !st) return <div className="scroll"><p className="lead">The virtual drive isn't available.</p></div>;
  const on = msd.drive.connected, off = busy || msd.busy || !link.ready;
  const images = Object.entries(st.images).sort(([a], [b]) => a.localeCompare(b));
  return <div className="scroll"><p className="lead">{on ? `${msd.drive.image?.name ?? "An image"} is connected to ${host}.` : "No image is connected."}</p>
    {images.map(([name, i]) => { const mine = on && msd.drive.image?.name === name; return <div className="file" key={name}><span><b>{name}</b><small>{i.complete ? size(i.size) : "Incomplete upload"}</small></span>
      {sure === name ? <><button className="quiet" onClick={() => setSure(null)}>Keep</button><button className="danger" disabled={off} onClick={() => { setSure(null); act(() => link.post("msd/remove", {image: name})); }}>Delete</button></>
        : <>{!mine && <button className="quiet" disabled={off || on} onClick={() => setSure(name)} aria-label={`Delete ${name}`}>Delete</button>}
          {(mine || i.complete) && <button className={mine ? "quiet" : "primary"} disabled={off || (on && !mine)} onClick={() => act(() => mine ? link.post("msd/set_connected", {connected: 0}) : link.connectImage(name))}>{mine ? "Disconnect" : "Connect"}</button>}</>}</div>; })}
    {on && !images.some(([n]) => n === msd.drive.image?.name) && <button disabled={off} onClick={() => act(() => link.post("msd/set_connected", {connected: 0}))}>Disconnect</button>}
    {up ? <div className="file"><span><b>{up.name}</b><progress value={up.part}/><small>{Math.floor(up.part * 100)}% uploaded. Keep this page open.</small></span><button className="quiet" onClick={up.cancel}>Cancel</button></div>
      : <><input type="file" hidden ref={file} onChange={async e => { const f = e.target.files[0]; e.target.value = ""; if (f) say(await link.uploadImage(f) ?? `${f.name} is ready to connect`); }}/>
        <button disabled={on || msd.busy} onClick={() => file.current.click()}>Upload an image</button></>}
    <p className="note">{on ? "Ports stay locked while an image is connected." : `${size(st.parts?.[""]?.free ?? 0)} free on the PiKVM.`}</p></div>;
}

function More({say}) {
  const mouse = link.state.hid?.mouse?.outputs;
  const set = async v => { link.releaseAll(); const error = await link.post("hid/set_params", {mouse_output: v}); if (error) say(error); };
  return <div className="scroll">
    {mouse?.available.length > 1 && <><p className="lead" id="mm">Mouse mode</p><div className="row" role="group" aria-labelledby="mm">
      {[["usb", "Absolute"], ["usb_rel", "Relative"]].map(([v, l]) => <button key={v} className="key" aria-pressed={mouse.active === v} onClick={() => set(v)}>{l}</button>)}</div>
      <p className="note">Try relative if the pointer doesn't move, which can happen in a BIOS.</p></>}
    <a className="btn" href="/kvm/">Open the full console</a><button onClick={() => link.logout()}>Log out</button></div>;
}

function Login() {
  const [error, setError] = useState(null), [busy, setBusy] = useState(false);
  const submit = async e => { e.preventDefault(); const f = new FormData(e.target); setBusy(true); const r = await link.login(f.get("user").trim(), f.get("passwd")); setBusy(false); setError(r); };
  return <main className="login"><form onSubmit={submit}><h1>Log in to PiKVM</h1>
    <label htmlFor="user">Username</label><input id="user" name="user" className="field" defaultValue="admin" autoComplete="username" autoCapitalize="off" autoCorrect="off" required/>
    <label htmlFor="passwd">Password</label><input id="passwd" name="passwd" type="password" className="field" autoComplete="current-password" required/>
    {error && <p className="error" role="alert">{error}</p>}<button className="primary" disabled={busy}>{busy ? "Logging in" : "Log in"}</button></form></main>;
}

function Console() {
  const [tab, setTab] = useState("Trackpad"), [msg, setMsg] = useState(null), [view, setView] = useState({z: 1, cx: .5, cy: .5});
  const [cursor, show] = useReducer((c, p) => ({...p, n: c.n + 1}), {x: .5, y: .5, n: 0});
  const cur = useRef(cursor), mt = useRef(0), shell = useRef(), plane = useRef(), lastPort = useRef(null);
  const {list, current, busy} = link.ports, {switching, video, ready} = link, on = link.status === "on" && !!link.state.gpio;
  const media = !!link.state.msd?.drive?.connected;
  const name = n => list.find(p => p.n === n)?.name || `Port ${n}`;
  const say = (t, act) => { setMsg({t, act}); clearTimeout(mt.current); mt.current = setTimeout(() => setMsg(null), act ? 7000 : 3000); };

  // Fill the visible area, also above the phone's keyboard
  useEffect(() => {
    const vv = window.visualViewport, f = () => { shell.current.style.height = `${vv.height}px`; shell.current.classList.toggle("typing", vv.height < innerHeight * .75 && vv.scale < 1.05); scrollTo(0, 0); };
    f(); vv.addEventListener("resize", f); return () => vv.removeEventListener("resize", f);
  }, []);
  // Someone may use the buttons on the switch itself
  useEffect(() => {
    if (current === null) return;
    if (lastPort.current !== null && lastPort.current !== current) { link.releaseAll(); setView({z: 1, cx: .5, cy: .5}); say(`Now on ${name(current)}`); }
    lastPort.current = current;
  }, [current]);
  useEffect(() => { if (!link.upload) return; const f = e => e.preventDefault(); addEventListener("beforeunload", f); return () => removeEventListener("beforeunload", f); }, [!!link.upload]);

  const moveTo = (x, y, follow) => { x = clamp(x, 0, 1); y = clamp(y, 0, 1); cur.current = {x, y}; show({x, y}); link.moveTo(x, y); if (follow) setView(v => v.z > 1 ? {...v, cx: x, cy: y} : v); };
  const move = (dx, dy) => { if (!link.absolute) return link.moveBy(dx, dy); const r = plane.current.getBoundingClientRect(); moveTo(cur.current.x + dx / r.width, cur.current.y + dy / r.height, true); };
  const click = b => { link.button(b, true); link.button(b, false); };
  const tap = (x, y) => { if (link.absolute) moveTo(x, y); click("left"); };
  const eject = async () => { setMsg(null); const e = await link.post("msd/set_connected", {connected: 0}); if (e) say(e); };
  const select = async p => {
    if (media) return say("Disconnect the drive before switching ports", ["Disconnect drive", eject]);
    const error = await link.select(p); if (error) say(error);
  };
  const changing = switching ?? (busy && current === null);
  const title = !on ? "Connecting" : switching ? `Switching to ${name(switching)}` : current !== null ? name(current) : changing ? "Switching" : "Port unknown";
  const status = !on ? "Waiting for the PiKVM" : changing ? "Waiting for the switch to confirm" : current === null ? "The switch isn't reporting its port"
    : `Port ${current}${video.online ? `, ${video.width} × ${video.height}` : video.starting ? "" : ", no picture"}${link.state.hid?.keyboard?.online === false ? ", USB not connected" : ""}`;
  const empty = !on ? ["Connecting", ""] : changing ? ["Switching", ""] : current === null ? ["Port unknown", "Check the front panel and the selector cable. Input is off until the port is known."]
    : video.starting ? ["Loading the picture", ""] : !video.online ? ["No picture", "The host may be off, asleep or missing its VGA cable."] : null;
  const host = current !== null ? name(current) : "the host";
  return <main className="app" ref={shell}>
    <header><div><h1>{title}</h1><p role="status">{status}</p></div>
      <button className="quiet" onClick={() => setView(v => v.z > 1 ? {z: 1, cx: .5, cy: .5} : {z: 2, cx: cur.current.x, cy: cur.current.y})}>{view.z > 1 ? "Fit screen" : "Zoom in"}</button></header>
    <div className="wrap"><Screen {...{cursor, view, setView, tap, video, planeRef: plane}}/>
      {empty && <div className="empty"><b>{empty[0]}</b><span>{empty[1]}</span></div>}
      {msg && <div className="msg" role="alert"><span>{msg.t}</span>{msg.act && <button onClick={msg.act[1]}>{msg.act[0]}</button>}</div>}</div>
    <div className="bank" role="group" aria-label="Switch ports">{list.map(p => <PortKey key={p.n} port={p} current={current === p.n && !switching} busy={!ready} locked={media && current !== p.n} onSelect={select} say={say}/>)}</div>
    <section className="tool">
      {tab === "Trackpad" && <><Trackpad {...{move, click}}/><div className="row"><MouseButton name="left" label="Left"/><MouseButton name="right" label="Right"/></div></>}
      {tab === "Keys" && <Keys say={say}/>}{tab === "Paste" && <Paste {...{host, say}}/>}{tab === "Drive" && <Drive {...{host, say}}/>}{tab === "More" && <More say={say}/>}
    </section>
    <nav aria-label="Tools">{TABS.map(t => <button key={t} aria-current={tab === t ? "page" : undefined} onClick={() => setTab(t)}>{t}{t === "Keys" && MODS.some(([k]) => link.held(k)) && <em aria-label="keys held"/>}{t === "Drive" && media && <em aria-label="connected"/>}</button>)}</nav>
  </main>;
}

function App() {
  useSyncExternalStore(link.subscribe, () => link.version);
  return link.status === "login" ? <Login/> : <Console/>;
}
link.start();
createRoot(document.getElementById("root")).render(<App/>);
