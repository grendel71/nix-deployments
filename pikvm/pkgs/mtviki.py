# KVMD user-GPIO driver for the MT-VIKI 8-port switch's wired-selector socket.
#
# Command line (open drain): low 20 ms, released 20 ms, low 20 ms * port.
# Status line: about once a second the switch pulls it low for 20 ms * port.
#
# The selected port is only ever taken from the status line. A command is never
# assumed to have worked, and nothing is sent while the port is unknown.

import asyncio
import glob
import os
import threading
import time

from typing import Any
from typing import Callable
from typing import Final

import gpiod

from ...errors import IsBusyError

from ...logging import get_logger

from ... import aiotools

from ...yamlconf import Section
from ...yamlconf import Option

from ...validators.basic import valid_float_f01
from ...validators.basic import valid_number
from ...validators.hw import valid_gpio_pin
from ...validators.os import valid_abs_path

from . import GpioError
from . import GpioOperationError
from . import GpioDriverOfflineError
from . import BaseUserGpioDriver


# =====
_PORTS: Final[int] = 8
_UNIT: Final[float] = 0.02
_TOLERANCE_MS: Final[float] = 5.0


class MtVikiMediaError(GpioOperationError):
    def __init__(self) -> None:
        super().__init__("Disconnect the virtual drive before switching ports")


class MtVikiSwitchError(GpioOperationError):
    def __init__(self, port: int, actual: (int | None)) -> None:
        super().__init__(f"Requested port {port}, but the switch reports {actual or 'nothing'}")


class MtVikiIsBusyError(IsBusyError, GpioError):
    def __init__(self) -> None:
        super().__init__("The switch is already changing ports, please try again later")


# =====
def decode_low(ns: int) -> (int | None):
    ms = ns / 1_000_000
    unit_ms = _UNIT * 1000
    port = round(ms / unit_ms)
    if 1 <= port <= _PORTS and abs(ms - port * unit_ms) <= _TOLERANCE_MS:
        return port
    return None


def command_pulses(port: int) -> list[tuple[bool, float]]:
    if not (1 <= port <= _PORTS):
        raise ValueError(f"Invalid port: {port}")
    return [(False, _UNIT), (True, _UNIT), (False, _UNIT * port)]


def media_attached(gadget_path: str) -> bool:
    for path in glob.glob(os.path.join(gadget_path, "functions/mass_storage.*/lun.*/file")):
        with open(path) as file:
            if file.read().strip():
                return True
    return False


class PortFilter:
    # Accepts a port after two equal readings in a row
    def __init__(self) -> None:
        self.__prev: (int | None) = None

    def feed(self, port: (int | None)) -> (int | None):
        confirmed = (port if port == self.__prev else None)
        self.__prev = port
        return confirmed


# =====
class Plugin(BaseUserGpioDriver):  # pylint: disable=too-many-instance-attributes
    def __init__(
        self,
        instance_name: str,
        notifier: aiotools.AioNotifier,
        c: Section,
    ) -> None:

        super().__init__(instance_name, notifier, c)

        self.__device_path:    Final[str]   = c.device
        self.__status_pin:     Final[int]   = c.status_pin
        self.__command_pin:    Final[int]   = c.command_pin
        self.__status_timeout: Final[float] = c.status_timeout
        self.__gadget_path:    Final[str]   = c.gadget

        self.__port: (int | None) = None
        self.__filter = PortFilter()
        self.__confirmed = asyncio.Event()
        self.__lock = asyncio.Lock()

        self.__command_req: (gpiod.LineRequest | None) = None
        self.__stop_event = threading.Event()

    @classmethod
    def get_plugin_options(cls) -> dict:
        return {
            "device":         Option("/dev/kvmd-gpio", type=valid_abs_path),
            "status_pin":     Option(23,  type=valid_gpio_pin),
            "command_pin":    Option(24,  type=valid_gpio_pin),
            "status_timeout": Option(5.0, type=valid_float_f01),
            "gadget":         Option("/sys/kernel/config/usb_gadget/kvmd", type=valid_abs_path),
        }

    @classmethod
    def get_pin_validator(cls) -> Callable[[Any], Any]:
        return valid_number.mk(min=1, max=_PORTS, name="MT-VIKI port")

    # =====

    async def prepare(self) -> None:
        # Open drain, so the line is only ever pulled low or released
        self.__command_req = gpiod.request_lines(
            self.__device_path,
            consumer="kvmd::mtviki::command",
            config={
                self.__command_pin: gpiod.LineSettings(
                    direction=gpiod.line.Direction.OUTPUT,
                    drive=gpiod.line.Drive.OPEN_DRAIN,
                    output_value=gpiod.line.Value.ACTIVE,
                ),
            },
        )

    async def run(self) -> None:
        loop = asyncio.get_running_loop()
        thread = threading.Thread(target=self.__status_worker, args=(loop,), daemon=True)
        thread.start()
        try:
            await asyncio.to_thread(thread.join)
            raise RuntimeError(f"{self}: status reader died")
        finally:
            self.__stop_event.set()

    async def cleanup(self) -> None:
        self.__stop_event.set()
        if self.__command_req:
            self.__command_req.release()
            self.__command_req = None

    async def read(self, pin: str) -> bool:
        if self.__port is None:
            raise GpioDriverOfflineError(self)
        return (self.__port == int(pin))

    def check_write(self, pin: str) -> None:
        # Called before the operation is started, so the user can see the reason
        _ = pin
        if self.__lock.locked():
            raise MtVikiIsBusyError()
        self.__check_ready()

    async def write(self, pin: str, state: bool) -> None:
        if not state:
            return
        port = int(pin)
        async with self.__lock:
            self.__check_ready()
            if self.__port == port:
                return
            get_logger(0).info("%s: Switching port %s -> %d ...", self, self.__port, port)
            self.__set_port(None)
            self.__filter = PortFilter()
            self.__confirmed.clear()
            await asyncio.to_thread(self._send, command_pulses(port))
            try:
                await asyncio.wait_for(self.__confirmed.wait(), self.__status_timeout)
            except TimeoutError:
                pass
            if self.__port != port:
                raise MtVikiSwitchError(port, self.__port)
            get_logger(0).info("%s: Port %d is confirmed", self, port)

    # =====

    def __check_ready(self) -> None:
        if self.__port is None:
            raise GpioDriverOfflineError(self)
        if media_attached(self.__gadget_path):
            raise MtVikiMediaError()

    def __set_port(self, port: (int | None)) -> None:
        if self.__port != port:
            self.__port = port
            self._notifier.notify()

    def _on_reading(self, port: (int | None)) -> None:
        confirmed = self.__filter.feed(port)
        if confirmed is not None:
            self.__set_port(confirmed)
            self.__confirmed.set()
        elif port is not None and port != self.__port:
            self.__set_port(None)  # Changed by hand, wait for the second reading

    def _on_silence(self) -> None:
        self.__filter = PortFilter()
        if self.__port is not None:
            get_logger(0).error("%s: No valid status from the switch", self)
        self.__set_port(None)

    def _send(self, pulses: list[tuple[bool, float]]) -> None:
        assert self.__command_req
        try:
            for (level, delay) in pulses:
                self.__command_req.set_value(self.__command_pin, gpiod.line.Value(level))
                time.sleep(delay)
        finally:
            self.__command_req.set_value(self.__command_pin, gpiod.line.Value.ACTIVE)

    def __status_worker(self, loop: asyncio.AbstractEventLoop) -> None:
        with gpiod.request_lines(
            self.__device_path,
            consumer="kvmd::mtviki::status",
            config={
                self.__status_pin: gpiod.LineSettings(
                    direction=gpiod.line.Direction.INPUT,
                    edge_detection=gpiod.line.Edge.BOTH,
                ),
            },
        ) as req:
            fall_ns: (int | None) = None
            valid_ts = time.monotonic()
            while not self.__stop_event.is_set():
                if req.wait_edge_events(0.5):
                    for event in req.read_edge_events():
                        if event.event_type == event.Type.FALLING_EDGE:
                            fall_ns = event.timestamp_ns
                        elif fall_ns is not None:
                            port = decode_low(event.timestamp_ns - fall_ns)
                            fall_ns = None
                            if port is not None:
                                valid_ts = time.monotonic()
                            loop.call_soon_threadsafe(self._on_reading, port)
                if valid_ts + self.__status_timeout < time.monotonic():
                    valid_ts = time.monotonic()
                    loop.call_soon_threadsafe(self._on_silence)

    def __str__(self) -> str:
        return f"MT-VIKI({self._instance_name})"

    __repr__ = __str__
