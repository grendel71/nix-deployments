import json
import subprocess
import sys
import tempfile
import threading
import unittest
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


HERE = Path(__file__).resolve().parent
ANSWERS = ["42", "144", "13", "7", "[1, 4, 9]", "Paris", "Tokyo", "Canberra"]
GOOD_TOOL = {"type": "function", "function": {
    "name": "get_weather", "arguments": '{"city": "Paris"}',
}}


@contextmanager
def fake_server(messages):
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            message = messages[len(requests)]
            requests.append((self.path, request))
            body = json.dumps({"choices": [{"message": message}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", requests
        finally:
            server.shutdown()
            thread.join()


class QualityGateTests(unittest.TestCase):
    def run_gate(self, tool=GOOD_TOOL, needle="4417-ZETA", answers=ANSWERS, suffix=""):
        messages = [{"tool_calls": [tool]}, {"content": needle}]
        messages.extend({"content": answer} for answer in answers)
        with tempfile.TemporaryDirectory() as directory, fake_server(messages) as (url, requests):
            out = Path(directory) / "quality.json"
            run = subprocess.run(
                [sys.executable, str(HERE / "quality_gate.py"), "--url", url + suffix,
                 "--model", "test-model", "--out", str(out)],
                capture_output=True, text=True, timeout=5,
            )
            self.assertTrue(out.is_file(), run.stderr)
            return run.returncode, json.loads(out.read_text()), requests

    def test_passes_with_seven_correct_answers(self):
        status, result, requests = self.run_gate(answers=ANSWERS[:-1] + ["Sydney"], suffix="/v1/")
        self.assertEqual(status, 0)
        self.assertEqual(result, {"tool_call": True, "needle": True,
                                  "qa_correct": 7, "qa_total": 8, "pass": True})
        self.assertEqual(len(requests), 10)
        for path, payload in requests:
            self.assertEqual(path, "/v1/chat/completions")
            self.assertEqual(payload["model"], "test-model")
            self.assertEqual(payload["temperature"], 0)
            self.assertEqual(payload["reasoning_effort"], "off")
        self.assertEqual(requests[0][1]["tools"][0]["function"]["name"], "get_weather")
        needle = requests[1][1]
        self.assertEqual(needle["max_tokens"], 32)
        prompt = needle["messages"][-1]["content"]
        self.assertIn("4417-ZETA", prompt.splitlines()[0])
        self.assertGreater(len(prompt), 160000)
        self.assertTrue(prompt.splitlines()[-1].endswith("?"))
        self.assertEqual(len({request[1]["messages"][-1]["content"] for request in requests[2:]}), 8)

    def test_rejects_wrong_tool_name_arguments_and_city(self):
        for name, arguments in [("weather", '{"city": "Paris"}'),
                                ("get_weather", '{"city": Paris}'),
                                ("get_weather", '{"city": "Rome"}')]:
            with self.subTest(name=name, arguments=arguments):
                tool = {"type": "function", "function": {"name": name, "arguments": arguments}}
                status, result, _ = self.run_gate(tool=tool)
                self.assertEqual(status, 1)
                self.assertEqual(result, {"tool_call": False, "needle": True,
                                          "qa_correct": 8, "qa_total": 8, "pass": False})

    def test_rejects_wrong_needle_with_correct_tool_and_qa(self):
        status, result, _ = self.run_gate(needle="4417-ZETAX")
        self.assertEqual(status, 1)
        self.assertEqual(result, {"tool_call": True, "needle": False,
                                  "qa_correct": 8, "qa_total": 8, "pass": False})

    def test_rejects_six_correct_answers_with_correct_tool_and_needle(self):
        status, result, _ = self.run_gate(answers=ANSWERS[:-2] + ["Tokyo or Osaka", "Sydney"])
        self.assertEqual(status, 1)
        self.assertEqual(result, {"tool_call": True, "needle": True,
                                  "qa_correct": 6, "qa_total": 8, "pass": False})


class MakeVariantTests(unittest.TestCase):
    def test_replaces_adds_and_removes_flags_and_merges_config_and_env(self):
        base = {
            "args": ["--prefill", "4096", "--kv", "int8", "--old-switch", "--keep", "-2",
                     "--resident-budget-gib=12"],
            "env": {"KEEP": "yes", "REPLACE": "old"},
            "parallel": 2, "model_name": "qwen4-35b", "host": "0.0.0.0", "port": 8080,
        }
        overrides = {
            "args": {"--prefill": 2048, "--kv": None, "--old-switch": None,
                     "--resident-budget-gib": "10", "--ple-io": "mmap", "--new-switch": True},
            "config": {"parallel": 1, "layer_split": "auto", "host": "0.0.0.0", "port": 9999},
            "env": {"REPLACE": "new", "NEW": "1"},
        }
        with tempfile.TemporaryDirectory() as directory:
            baseline, changes, out = (Path(directory) / name for name in ("base", "changes", "out"))
            baseline.write_text(json.dumps(base))
            changes.write_text(json.dumps(overrides))
            run = subprocess.run(
                [sys.executable, str(HERE / "make_variant.py"), str(baseline), str(changes), str(out)],
                capture_output=True, text=True, timeout=5,
            )
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertEqual(json.loads(out.read_text()), {
                "args": ["--prefill", "2048", "--keep", "-2", "--resident-budget-gib", "10",
                         "--ple-io", "mmap", "--new-switch"],
                "env": {"KEEP": "yes", "REPLACE": "new", "NEW": "1"},
                "parallel": 1, "layer_split": "auto", "model_name": "qwen4-35b",
                "host": "127.0.0.1", "port": 8090,
            })
            self.assertEqual(json.loads(baseline.read_text()), base)
