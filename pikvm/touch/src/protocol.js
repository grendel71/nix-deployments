// kvmd's websocket format and state updates, see kvmd/apps/kvmd/api/hid.py
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const named = (op, state, name) => Uint8Array.from([op, state ? 1 : 0, ...new TextEncoder().encode(name)]);
const delta = (op, {x, y}) => new Uint8Array(Int8Array.of(op, 0, clamp(x, -127, 127), clamp(y, -127, 127)).buffer);

export function encode(type, ev) {
  switch (type) {
    case "key": return named(1, ev.state, ev.key);
    case "mouse_button": return named(2, ev.state, ev.button);
    case "mouse_move": return Uint8Array.of(3, ev.x >> 8 & 255, ev.x & 255, ev.y >> 8 & 255, ev.y & 255);
    case "mouse_relative": return delta(4, ev);
    case "mouse_wheel": return delta(5, ev);
  }
  throw new Error(`Unknown event: ${type}`);
}

// kvmd sends the full state once, then only what changed
export function merge(old, type, ev) {
  const next = {...old, ...ev};
  if (type === "gpio" && old?.state && ev.state) next.state = {
    inputs: {...old.state.inputs, ...ev.state.inputs},
    outputs: {...old.state.outputs, ...ev.state.outputs},
  };
  if (type === "msd" && old?.storage && ev.storage) next.storage = {...old.storage, ...ev.storage};
  return next;
}

// Port keys come from the "Switch" menu defined in pikvm/kvmd.nix
export function ports(gpio) {
  const list = [];
  let current = null, busy = false;
  for (const row of gpio?.model?.view.table ?? []) {
    const find = t => row?.find(i => i.type === t);
    const [label, led, out] = [find("label"), find("input"), find("output")];
    const m = /^(\d+)\s*(.*)$/.exec(label?.text ?? "");
    if (!m || !led || !out) continue;
    const n = Number(m[1]), input = gpio.state.inputs[led.channel];
    list.push({n, name: m[2], channel: out.channel});
    if (input?.online && input.state) current = n;
    if (gpio.state.outputs[out.channel]?.busy) busy = true;
  }
  return {list, current, busy};
}

// true or false once our viewer is identified by uStreamer's cookie, else null
export function streamLost(streamer, key, cookie) {
  const m = /(?:^|;\s*)stream_client=([^;/]*)\/([^;]*)/.exec(cookie);
  return m && m[1] === key ? !(m[2] in (streamer.stream?.clients_stat ?? {})) : null;
}
