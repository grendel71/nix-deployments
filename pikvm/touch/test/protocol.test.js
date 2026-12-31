import test from "node:test";
import assert from "node:assert/strict";
import {encode, merge, ports, streamLost} from "../src/protocol.js";
import {charToKey, edits} from "../src/keys.js";

const bytes = (type, ev) => [...encode(type, ev)];
const text = s => [...Buffer.from(s)];

test("HID events use kvmd's binary format", () => {
  assert.deepEqual(bytes("key", {key: "KeyA", state: true}), [1, 1, ...text("KeyA")]);
  assert.deepEqual(bytes("key", {key: "KeyA", state: false}), [1, 0, ...text("KeyA")]);
  assert.deepEqual(bytes("mouse_button", {button: "left", state: true}), [2, 1, ...text("left")]);
  assert.deepEqual(bytes("mouse_move", {x: -32768, y: 32767}), [3, 0x80, 0, 0x7f, 0xff]);
  assert.deepEqual(bytes("mouse_relative", {x: -5, y: 300}), [4, 0, 251, 127]);
  assert.deepEqual(bytes("mouse_wheel", {x: 0, y: -1}), [5, 0, 0, 255]);
});

const row = (n, label) => [{type: "label", text: label}, {type: "input", channel: `port${n}_led`}, {type: "output", channel: `port${n}`}];
const led = (state, online = true) => ({online, state});
const gpio = {
  model: {view: {table: [row(1, "1"), row(6, "6 pve3")]}},
  state: {inputs: {port1_led: led(false), port6_led: led(true)}, outputs: {port1: {busy: false}, port6: {busy: false}}},
};

test("ports come from the GPIO view", () => {
  assert.deepEqual(ports(gpio), {
    list: [{n: 1, name: "", channel: "port1"}, {n: 6, name: "pve3", channel: "port6"}],
    current: 6, busy: false,
  });
});

test("the port is unknown when the switch is silent", () => {
  const off = merge(gpio, "gpio", {state: {inputs: {port1_led: led(false, false), port6_led: led(false, false)}}});
  assert.equal(ports(off).current, null);
  assert.equal(ports(off).list.length, 2);
  assert.equal(ports(null).current, null);
});

test("partial updates keep the rest", () => {
  const g = merge(gpio, "gpio", {state: {inputs: {port6_led: led(false)}, outputs: {port1: {busy: true}}}});
  assert.equal(ports(g).current, null);
  assert.equal(ports(g).busy, true);
  assert.deepEqual(g.state.inputs.port1_led, led(false));
  const msd = {online: true, drive: {connected: false}, storage: {images: {"a.iso": {}}, uploading: null}};
  const m = merge(msd, "msd", {storage: {images: {}}});
  assert.deepEqual(m.storage, {images: {}, uploading: null});
  assert.deepEqual(m.drive, {connected: false});
  assert.equal(merge({storage: {images: {}}}, "msd", {storage: null}).storage, null);
});

test("a stream that kvmd no longer serves is lost", () => {
  const s = ids => ({stream: {clients_stat: Object.fromEntries(ids.map(i => [i, {}]))}});
  assert.equal(streamLost(s(["abc"]), "k", "stream_client=k/abc"), false);
  assert.equal(streamLost(s([]), "k", "x=1; stream_client=k/abc"), true);
  assert.equal(streamLost(s([]), "k", "stream_client=other/abc"), null);
});

test("characters map to US keys, including phone punctuation", () => {
  assert.deepEqual(charToKey("a"), ["KeyA", false]);
  assert.deepEqual(charToKey("!"), ["Digit1", true]);
  assert.deepEqual(charToKey("\n"), ["Enter", false]);
  assert.deepEqual(charToKey("\u201c"), ["Quote", true]);
  assert.deepEqual(charToKey("\u2019"), ["Quote", false]);
  assert.deepEqual(charToKey("\u2013"), ["Minus", false]);
  assert.equal(charToKey("é"), null);
});

test("field edits only count characters the host received", () => {
  assert.deepEqual(edits("", "ab"), {back: 0, add: "ab", bad: 0});
  assert.deepEqual(edits("teh", "the "), {back: 2, add: "he ", bad: 0});
  assert.deepEqual(edits("a", "a\u00e9"), {back: 0, add: "", bad: 1});
  assert.deepEqual(edits("a\u00e9b", "a\u00e9"), {back: 1, add: "", bad: 0});
  assert.deepEqual(edits("a\u00e9", "a"), {back: 0, add: "", bad: 0});
  assert.deepEqual(edits("a", "a\u{1F600}"), {back: 0, add: "", bad: 1});
  assert.deepEqual(edits("\u{1F600}", "\u{1F601}"), {back: 0, add: "", bad: 1});
});
