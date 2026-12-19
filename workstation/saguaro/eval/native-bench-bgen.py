import time

import saguaro

bench = saguaro.MB


class BatchSession(bench.Session):
    def gen(self, ids, n_new):
        if not self.batch or n_new == 1:
            return super().gen(ids, n_new)

        t_sent = time.time()
        first = None
        tokens = []
        read = {"prompt": len(ids), "reused": 0, "prompt_ms": 0.0}
        payload = ",".join(map(str, ids))
        self.p.stdin.write(f"BGEN 0 {n_new} temperature=0 {payload}\n")
        self.p.stdin.flush()
        while True:
            line, fields = bench._par_line(self)
            if not fields:
                continue
            prefix = fields[0]
            if prefix == "DONE":
                read = bench.parse_done(fields)
            elif prefix == "BRA" and fields[1:3] == ["0", "1"]:
                attrs = dict(word.split("=", 1) for word in fields[3:] if "=" in word)
                read.update(prompt=int(attrs["prompt"]), reused=int(attrs["reused"]),
                            prompt_ms=float(attrs["read_ms"]))
            elif prefix == "T" or (prefix == "BT" and fields[1] == "0"):
                if first is None:
                    first = time.time()
                tokens.append(int(fields[-1]))
            elif prefix == "BDONE" and fields[1] == "0":
                result = dict(read, produced=int(fields[2]), finish=fields[3],
                              decode_ms=float(fields[4]), d_acc=int(fields[7]), d_off=int(fields[8]))
                if result["produced"] != len(tokens):
                    raise RuntimeError("QFN batch completion count differs from its token stream")
                self.timing = (t_sent, first, time.time())
                return result, tokens
            elif fields[0:3] == ["BADM", "0", "0"]:
                self.timing = (t_sent, first, time.time())
                return read, tokens
            elif fields[0:3] == ["BRA", "0", "0"] or fields[0:2] == ["BRE", "0"]:
                raise RuntimeError("QFN batch request failed: " + " ".join(fields))
            else:
                self.lines.append(line.rstrip())


original_parallel_phase = bench.parallel_phase


def parallel_phase(session, slices, n_new, turns=None):
    if not session.batch or len(slices) != 1:
        return original_parallel_phase(session, slices, n_new, turns=turns)
    result, tokens = session.gen(slices[0], n_new)
    started, _, ended = session.timing
    speed = result["produced"] / (ended - started)
    if turns is not None:
        turns.append(bench.bench_turn("parallel 1 #1", result, session.timing, len(tokens)))
    return speed, [speed]


bench.Session = BatchSession
bench.parallel_phase = parallel_phase
raise SystemExit(saguaro.main())
