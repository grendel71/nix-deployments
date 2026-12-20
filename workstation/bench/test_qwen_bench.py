import json
import socket
import tempfile
import threading
import unittest
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from qwen_bench import build_prompt, main, stream_chat


@contextmanager
def fake_server(deltas=5, usage=True, timings=None, reject=None, completion_tokens=None,
                finish_reason=None, done=True, broken_decode=None, parallel_only=False):
    requests = []
    request_lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            with request_lock:
                requests.append((self.path, self.headers.get("Authorization"), payload))
                request_number = len(requests)
            if reject and reject in payload:
                self.send_error(400, f"Unsupported parameter: {reject}")
                return

            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            broken = payload["max_tokens"] == 256 and broken_decode and (
                not parallel_only or request_number >= 6
            )
            if broken and broken_decode == "truncated chunk":
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                self.wfile.write(b"100\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"word\"}}]}\n\n")
                return
            self.end_headers()
            if broken:
                self.send_chunk({"choices": [{"delta": {"content": "word"}}]})
                if broken_decode == "stop":
                    self.send_chunk({"choices": [{"delta": {}, "finish_reason": "stop"}]})
                    self.wfile.write(b"data: [DONE]\n\n")
                return
            for _ in range(deltas):
                self.send_chunk({"choices": [{"delta": {"content": "word"}}]})
            if finish_reason is not None:
                self.send_chunk({"choices": [{"delta": {}, "finish_reason": finish_reason}]})
            if usage:
                self.send_chunk({
                    "choices": [],
                    "usage": {"prompt_tokens": 42, "completion_tokens":
                              completion_tokens or payload["max_tokens"]},
                })
            if timings is not None:
                self.send_chunk({"choices": [], "timings": timings})
            if done:
                self.wfile.write(b"data: [DONE]\n\n")

        def send_chunk(self, chunk):
            self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.flush()

        def log_message(self, *args):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", requests
        finally:
            server.shutdown()
            thread.join()


class QwenBenchTests(unittest.TestCase):
    messages = [{"role": "user", "content": "Hi"}]

    def run_cli(self, url, *flags):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "results" / "bench.json"
            status = main(["--url", url, "--model", "test-model", "--label", "test",
                           "--out", str(out), *flags])
            return status, json.loads(out.read_text())

    def test_build_prompt_nonce_first_line(self):
        self.assertEqual(build_prompt(1000, "abc").splitlines()[0], "abc")
        self.assertNotEqual(build_prompt(1000, "abc"), build_prompt(1000, "def"))

    def test_build_prompt_length(self):
        self.assertTrue(3500 <= len(build_prompt(1000, "x")) <= 4500)

    def test_stream_chat_reads_usage(self):
        with fake_server(completion_tokens=5) as (url, requests):
            result = stream_chat(url, "test-model", self.messages, 10, api_key="test-key")
        self.assertEqual(result["completion_tokens"], 5)
        self.assertEqual(result["prompt_tokens"], 42)
        self.assertLessEqual(result["ttft_s"], result["total_s"])
        self.assertEqual(requests, [("/v1/chat/completions", "Bearer test-key", {
            "model": "test-model", "messages": self.messages, "max_tokens": 10,
            "stream": True, "stream_options": {"include_usage": True},
            "temperature": 0, "reasoning_effort": "off",
        })])

    def test_stream_chat_falls_back_to_delta_count(self):
        with fake_server(deltas=7, usage=False) as (url, _):
            result = stream_chat(url, "test-model", self.messages, 10)
        self.assertEqual(result["completion_tokens"], 7)

    def test_stream_chat_falls_back_to_llama_cpp_timings(self):
        timings = {"prompt_n": 41, "predicted_n": 9, "prompt_per_second": 600.0}
        with fake_server(usage=False, timings=timings) as (url, _):
            result = stream_chat(url, "test-model", self.messages, 10)
        self.assertEqual(result["completion_tokens"], 9)
        self.assertEqual(result["prompt_tokens"], 41)
        self.assertEqual(result["timings"], timings)

    def test_cli_writes_all_keys(self):
        with fake_server(timings={"prompt_per_second": 600.0}) as (url, requests):
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertEqual(status, 0)
        self.assertEqual(result.keys(), {
            "label", "url", "model", "started", "decode_tps", "decode_tps_median",
            "prompt_tokens", "prompt_tps", "prompt_ttft_s", "parallel2_tps_total",
            "prefix_reuse_ttft_s", "prefix_cold_ttft_s", "errors",
        })
        self.assertEqual(len(result["decode_tps"]), 3)
        self.assertIsNone(result["parallel2_tps_total"])
        self.assertEqual(result["prompt_tps"], 600.0)
        self.assertEqual(result["errors"], [])
        payloads = [payload for _, _, payload in requests]
        self.assertEqual([payload["max_tokens"] for payload in payloads],
                         [32, 256, 256, 256, 1, 1, 1])
        prompt, cold, reuse = [payload["messages"][0]["content"] for payload in payloads[-3:]]
        self.assertNotEqual(prompt.splitlines()[0], cold.splitlines()[0])
        self.assertEqual(cold, reuse)

    def test_cli_uses_sorted_corpus_for_long_prompts(self):
        with tempfile.TemporaryDirectory() as directory:
            corpus = Path(directory)
            (corpus / "z.txt").write_text("later file " * 4000, encoding="utf-8")
            (corpus / "a").mkdir()
            (corpus / "a" / "source.cpp").write_text("first file " * 1000, encoding="utf-8")
            (corpus / "b.bin").write_bytes(b"\x00\xff")
            (corpus / "c").touch()
            with fake_server() as (url, requests):
                status, result = self.run_cli(url, "--skip-parallel", "--prompt-source", str(corpus))
        self.assertEqual(status, 0, result["errors"])
        contents = [payload["messages"][0]["content"] for _, _, payload in requests]
        self.assertEqual(contents[:4], ["Write a long story about a lighthouse keeper."] * 4)
        prompt, prefix, reused = contents[4:]
        prompt_nonce, prompt_body = prompt.split("\n", 1)
        prefix_nonce, prefix_body = prefix.split("\n", 1)
        expected = "first file " * 1000 + "\n" + "later file " * 4000
        self.assertEqual(prompt_body, expected[:8192 * 4])
        self.assertEqual(prefix_body, expected[:4096 * 4])
        self.assertTrue(prompt_nonce and prefix_nonce)
        self.assertNotEqual(prompt_nonce, prefix_nonce)
        self.assertEqual(prefix, reused)

    def test_cli_rejects_a_corpus_too_small_for_the_long_prompt(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "tiny.md").write_text("too little text", encoding="utf-8")
            with fake_server() as (url, requests):
                status, result = self.run_cli(url, "--prompt-source", directory)
        self.assertEqual(status, 1)
        self.assertRegex(result["errors"][0], r"^prompt source: .*32768")
        self.assertEqual(requests, [])

    def test_cli_excludes_symlinks_from_corpus_requests(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            corpus = root / "corpus"
            corpus.mkdir()
            external = root / "outside.txt"
            external.write_text("outside corpus " * 3000, encoding="utf-8")
            (corpus / "a-outside.txt").symlink_to(external)
            (corpus / "b-outside-dir").symlink_to(root, target_is_directory=True)
            (corpus / "z-source.txt").write_text("local text " * 3000, encoding="utf-8")
            (corpus / "c-inside.txt").symlink_to(corpus / "z-source.txt")
            with fake_server() as (url, requests):
                status, result = self.run_cli(url, "--skip-parallel", "--prompt-source", str(corpus))
        self.assertEqual(status, 0, result["errors"])
        contents = [payload["messages"][0]["content"] for _, _, payload in requests]
        self.assertEqual(len(contents), 7)
        self.assertTrue(all("outside corpus" not in content for content in contents))
        self.assertEqual(contents[4].split("\n", 1)[1], ("local text " * 3000)[:32768])

    def test_in_tree_symlink_cannot_supply_missing_corpus_text(self):
        with tempfile.TemporaryDirectory() as directory:
            corpus = Path(directory)
            source = corpus / "source.txt"
            source.write_text("local text " * 2000, encoding="utf-8")
            (corpus / "alias.txt").symlink_to(source)
            with fake_server() as (url, requests):
                status, result = self.run_cli(url, "--prompt-source", directory)
        self.assertEqual(status, 1)
        self.assertRegex(result["errors"][0], r"^prompt source: .*32768")
        self.assertEqual(requests, [])

    def test_cli_retry_without_rejected_field_is_flagged(self):
        for field in ("reasoning_effort", "stream_options"):
            with self.subTest(field=field):
                with fake_server(reject=field) as (url, requests):
                    status, result = self.run_cli(url, "--skip-parallel")
                self.assertNotEqual(status, 0)
                self.assertTrue(any(field in error for error in result["errors"]))
                self.assertIn(field, requests[0][2])
                self.assertNotIn(field, requests[1][2])

    def test_stream_chat_raises_for_rejected_options(self):
        with fake_server(reject="reasoning_effort") as (url, requests):
            with self.assertRaisesRegex(ValueError, "rejected reasoning_effort"):
                stream_chat(url, "test-model", self.messages, 10)
        self.assertEqual(len(requests), 1)

    def test_cli_rejects_short_decode_sample(self):
        with fake_server(completion_tokens=5, timings={"prompt_per_second": 600.0}) as (url, _):
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertNotEqual(status, 0)
        self.assertTrue(any("decode 1" in e and "5 of 256" in e for e in result["errors"]))

    def test_cli_rejects_unterminated_decode(self):
        with fake_server(broken_decode="clean EOF", timings={"prompt_per_second": 600.0}) as (url, _):
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertNotEqual(status, 0)
        self.assertRegex(result["errors"][0], r"^decode 1: .*completion signal")

    def test_cli_rejects_count_free_early_stop(self):
        with fake_server(broken_decode="stop", timings={"prompt_per_second": 600.0}) as (url, _):
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertNotEqual(status, 0)
        self.assertRegex(result["errors"][0], r"^decode 1: .*finish_reason='stop'")

    def test_cli_accepts_stop_with_full_token_count(self):
        with fake_server(finish_reason="stop", done=False) as (url, _):
            status, result = self.run_cli(url)
        self.assertEqual(status, 0, result["errors"])

    def test_cli_records_truncated_chunk_during_parallel_decode(self):
        with fake_server(broken_decode="truncated chunk", parallel_only=True) as (url, _):
            status, result = self.run_cli(url)
        self.assertNotEqual(status, 0)
        self.assertTrue(all(tps > 0 for tps in result["decode_tps"]))
        self.assertIsNone(result["parallel2_tps_total"])
        self.assertRegex(result["errors"][0], r"^parallel decode: .*IncompleteRead")

    def test_cli_accepts_delta_count_estimate_for_decode(self):
        for finish_reason, done in ((None, True), ("length", False)):
            with self.subTest(finish_reason=finish_reason, done=done):
                with fake_server(usage=False, timings={"prompt_per_second": 600.0},
                                 finish_reason=finish_reason, done=done) as (url, _):
                    status, result = self.run_cli(url)
                self.assertEqual(status, 0, result["errors"])
                self.assertTrue(all(tps > 0 for tps in result["decode_tps"]))
                self.assertGreater(result["parallel2_tps_total"], 0)

    def test_cli_errors_when_prompt_metrics_missing(self):
        with fake_server(usage=False) as (url, _):
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertNotEqual(status, 0)
        self.assertTrue(any(e.startswith("prompt read:") for e in result["errors"]))

    def test_unreachable_server_records_error(self):
        with socket.socket() as closed_port:
            closed_port.bind(("127.0.0.1", 0))
            url = f"http://127.0.0.1:{closed_port.getsockname()[1]}"
            status, result = self.run_cli(url, "--skip-parallel")
        self.assertNotEqual(status, 0)
        self.assertTrue(result["errors"])


if __name__ == "__main__":
    unittest.main()
