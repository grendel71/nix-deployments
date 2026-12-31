const PLAIN = {Space: " ", Minus: "-", Equal: "=", Comma: ",", Period: ".", Slash: "/", Semicolon: ";", Quote: "'", BracketLeft: "[", BracketRight: "]", Backslash: "\\", Backquote: "`", Enter: "\n", Tab: "\t"};
const SHIFTED = {Minus: "_", Equal: "+", Comma: "<", Period: ">", Slash: "?", Semicolon: ":", Quote: '"', BracketLeft: "{", BracketRight: "}", Backslash: "|", Backquote: "~"};
const DIGITS = ")!@#$%^&*(";
// Phones replace typed quotes and dashes
const SMART = {"\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"', "\u2013": "-", "\u2014": "-", "\u00a0": " "};

const MAP = new Map();
for (const [code, c] of Object.entries(PLAIN)) MAP.set(c, [code, false]);
for (const [code, c] of Object.entries(SHIFTED)) MAP.set(c, [code, true]);
for (let i = 0; i < 10; i++) { MAP.set(String(i), ["Digit" + i, false]); MAP.set(DIGITS[i], ["Digit" + i, true]); }
for (const c of "abcdefghijklmnopqrstuvwxyz") { MAP.set(c, ["Key" + c.toUpperCase(), false]); MAP.set(c.toUpperCase(), ["Key" + c.toUpperCase(), true]); }

// Returns [code, needs shift] on a US layout, or null
export const charToKey = c => MAP.get(SMART[c] ?? c) ?? null;

// What to do on the host after the text field changed from prev to next.
// Characters without a key never reached the host, so they aren't deleted there.
export function edits(prev, next) {
  const [p, n] = [[...prev], [...next]];
  let i = 0;
  while (i < p.length && i < n.length && p[i] === n[i]) i++;
  const added = n.slice(i), ok = added.filter(charToKey);
  return {back: p.slice(i).filter(charToKey).length, add: ok.join(""), bad: added.length - ok.length};
}
