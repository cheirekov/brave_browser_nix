#!/usr/bin/env python3
"""Verify a staged br on a Linux graphical session with a disposable profile."""

import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time


PAGE = """<!doctype html>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy"
      content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">
<title>br graphical smoke test</title>
<style>
  body { margin: 0; background: white; }
  canvas, img { display: block; position: absolute; top: 8px; }
  canvas { left: 8px; }
  img { left: 56px; width: 32px; height: 32px; }
  a { position: absolute; top: 48px; left: 8px; }
</style>
<canvas id="canvas" width="32" height="32"></canvas>
<img id="image" alt="Blue square"
     src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='32' height='32'%3E%3Crect width='32' height='32' fill='%230040ff'/%3E%3C/svg%3E">
<a href="next.html">Next page</a>
<script>
  const context = document.querySelector('canvas').getContext('2d');
  context.fillStyle = '#ff4000';
  context.fillRect(0, 0, 32, 32);
</script>
"""
COLORS = [[255, 64, 0, 255], [0, 64, 255, 255]]


class SmokeError(Exception):
    pass


class DevTools:
    def __init__(self, to_browser, from_browser, timeout):
        self.to_browser = to_browser
        self.from_browser = from_browser
        self.deadline = time.monotonic() + timeout
        self.pending = b""
        self.request_id = 0

    def remaining(self):
        return max(0, self.deadline - time.monotonic())

    def send(self, method, params=None, session=None):
        self.request_id += 1
        request = {"id": self.request_id, "method": method, "params": params or {}}
        if session is not None:
            request["sessionId"] = session
        wire = (json.dumps(request) + "\0").encode()
        while wire:
            if not select.select([], [self.to_browser], [], self.remaining())[1]:
                raise SmokeError(f"timed out writing {method}")
            written = self.to_browser.write(wire)
            if written is not None:
                wire = wire[written:]

    def call(self, method, params=None, session=None):
        self.send(method, params, session)
        while self.remaining():
            message, separator, pending = self.pending.partition(b"\0")
            if separator:
                self.pending = pending
                response = json.loads(message)
                if response.get("id") != self.request_id:
                    continue
                if "error" in response:
                    raise SmokeError(f"{method}: {response['error']}")
                return response["result"]
            if not select.select([self.from_browser], [], [], self.remaining())[0]:
                break
            chunk = self.from_browser.read(65536)
            if not chunk:
                raise SmokeError(f"browser closed the DevTools pipe during {method}")
            self.pending += chunk
        raise SmokeError(f"timed out waiting for {method}")

    def evaluate(self, session, expression):
        result = self.call("Runtime.evaluate", {
            "expression": expression, "returnByValue": True, "awaitPromise": True,
        }, session)
        if "exceptionDetails" in result:
            raise SmokeError(f"page JavaScript failed: {result['result'].get('description')}")
        return result["result"].get("value")

    def wait_for_page(self, session, url, title=None):
        condition = (f"location.href === {json.dumps(url)} && "
                     "document.readyState === 'complete'")
        if title is not None:
            condition += f" && document.title === {json.dumps(title)}"
        while self.remaining():
            if self.evaluate(session, condition):
                return
            time.sleep(min(0.05, self.remaining()))
        raise SmokeError(f"page did not finish loading: {url}")


def verify_browser(devtools, root):
    product = devtools.call("Browser.getVersion")["product"]
    target = devtools.call("Target.createTarget", {"url": "about:blank"})["targetId"]
    session = devtools.call("Target.attachToTarget", {
        "targetId": target, "flatten": True,
    })["sessionId"]
    sandbox_url = "chrome://sandbox/"
    devtools.call("Page.navigate", {"url": sandbox_url}, session)
    devtools.wait_for_page(session, sandbox_url)
    sandbox = devtools.evaluate(session, """
        ({
          rows: [...document.querySelectorAll('#sandbox-status tr')]
            .map(row => [...row.cells].map(cell => cell.textContent.trim())),
          adequate: document.querySelector('#evaluation')?.textContent.trim()
        })
    """)
    statuses = dict(sandbox["rows"])
    layer = statuses.get("Layer 1 Sandbox")
    if layer is None:
        # Older Chromium lists the two layer-one sandbox mechanisms separately.
        layer = next((name for name in ("Namespace", "SUID")
                      if statuses.get(name + " Sandbox") == "Yes"), None)
    if (layer not in {"Namespace", "SUID"}
            or any(statuses.get(name) != "Yes"
                   for name in ("PID namespaces", "Network namespaces", "Seccomp-BPF sandbox"))
            or sandbox["adequate"] != "You are adequately sandboxed."):
        raise SmokeError(f"browser reported inadequate sandbox isolation: {sandbox}")
    print(f"{product}: {layer} sandbox, PID and network namespaces, seccomp-BPF")

    page = (root / "index.html").as_uri()
    devtools.call("Page.navigate", {"url": page}, session)
    devtools.wait_for_page(session, page, "br graphical smoke test")
    devtools.evaluate(session, "document.querySelector('img').decode()")
    screenshot = devtools.call("Page.captureScreenshot", {
        "format": "png",
        "clip": {"x": 0, "y": 0, "width": 96, "height": 48, "scale": 1},
    }, session)["data"]
    pixels = devtools.evaluate(session, f"""
        (async () => {{
          const screenshot = new Image();
          screenshot.src = 'data:image/png;base64,{screenshot}';
          await screenshot.decode();
          const canvas = document.createElement('canvas');
          canvas.getContext('2d').drawImage(screenshot, 0, 0);
          const context = canvas.getContext('2d');
          return [24, 72].map(x => Array.from(context.getImageData(x, 24, 1, 1).data));
        }})()
    """)
    if pixels != COLORS:
        raise SmokeError(f"unexpected composited canvas and image colors: {pixels}")
    print(f"compositor screenshot: canvas and local image pixels matched {pixels}")

    devtools.evaluate(session, "document.querySelector('a').click()")
    devtools.wait_for_page(session, (root / "next.html").as_uri(), "br smoke next page")
    if not (root / "config/br/Local State").is_file():
        raise SmokeError("wrapper did not create its isolated XDG config profile")
    print("local link navigation and isolated profile: ok")

    gpu = devtools.call("SystemInfo.getInfo")["gpu"]
    attrs = gpu.get("auxAttributes", {})
    print(f"GL renderer: {attrs.get('glRenderer') or 'unreported'}")
    graphics = gpu.get("featureStatus", {})
    print(f"GPU compositing: {graphics.get('gpu_compositing', 'unreported')}")
    # A browser can close the pipe before its shutdown acknowledgement arrives.
    devtools.send("Browser.close")


def run_browser(br, root, timeout):
    (root / "index.html").write_text(PAGE, encoding="utf-8")
    (root / "next.html").write_text(
        "<!doctype html><title>br smoke next page</title>Next page loaded", encoding="utf-8"
    )
    (root / "home").mkdir()
    env = os.environ.copy()
    if env.get("DISPLAY") and "XAUTHORITY" not in env:
        env["XAUTHORITY"] = str(Path.home() / ".Xauthority")
    env["HOME"] = str(root / "home")
    for kind in ("CONFIG", "CACHE", "DATA", "STATE"):
        env[f"XDG_{kind}_HOME"] = str(root / kind.lower())

    with ExitStack() as stack:
        read_request, write_request = os.pipe()
        child_input = stack.enter_context(os.fdopen(read_request, "rb", buffering=0))
        to_browser = stack.enter_context(os.fdopen(write_request, "wb", buffering=0))
        read_response, write_response = os.pipe()
        from_browser = stack.enter_context(os.fdopen(read_response, "rb", buffering=0))
        child_output = stack.enter_context(os.fdopen(write_response, "wb", buffering=0))
        log = stack.enter_context((root / "browser.log").open("w+b"))
        with subprocess.Popen([
            "bash", "-c", 'ulimit -c 0; exec 3<&"$1" 4>&"$2"; shift 2; exec "$@"',
            "br-smoke", str(read_request), str(write_response), str(br),
            "--no-first-run", "--no-default-browser-check", "--password-store=basic",
            "--disable-background-networking", "--disable-component-update",
            "--host-resolver-rules=MAP * ~NOTFOUND", "--proxy-server=http://127.0.0.1:9",
            "--proxy-bypass-list=<-loopback>", "--force-device-scale-factor=1",
            "--force-color-profile=srgb",
            "--window-size=800,600", "--app=about:blank", "--remote-debugging-pipe",
        ], env=env, pass_fds=(read_request, write_response), stdout=log, stderr=log,
           start_new_session=True) as browser:
            child_input.close()
            child_output.close()
            os.set_blocking(write_request, False)
            devtools = DevTools(to_browser, from_browser, timeout)
            try:
                verify_browser(devtools, root)
                if browser.wait(timeout=5) != 0:
                    raise SmokeError(f"browser exited with status {browser.returncode}")
            except (OSError, ValueError, SmokeError, subprocess.TimeoutExpired) as error:
                log.seek(max(0, log.seek(0, os.SEEK_END) - 8192))
                sys.stderr.write(log.read().decode(errors="replace"))
                raise SmokeError(str(error)) from error
            finally:
                if browser.poll() is None:
                    try:
                        os.killpg(browser.pid, signal.SIGTERM)
                        browser.wait(timeout=3)
                    except ProcessLookupError:
                        pass
                    except subprocess.TimeoutExpired:
                        os.killpg(browser.pid, signal.SIGKILL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("result", type=Path, help="Nix result with bin/br, or the br executable")
    parser.add_argument("--timeout", type=int, default=45, help="test deadline in seconds")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    br = args.result / "bin/br" if args.result.is_dir() else args.result
    if not br.is_file() or not os.access(br, os.X_OK):
        parser.error(f"not an executable: {br}")
    if not (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")):
        parser.error("run from a graphical Linux session with DISPLAY or WAYLAND_DISPLAY")
    try:
        with tempfile.TemporaryDirectory(prefix="br-smoke-", dir="/tmp") as directory:
            run_browser(br.resolve(), Path(directory), args.timeout)
    except (OSError, SmokeError) as error:
        print(f"smoke_browser: {error}", file=sys.stderr)
        return 1
    print("graphical browser smoke test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
