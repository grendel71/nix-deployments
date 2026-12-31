import asyncio

import pytest

from kvmd.plugins.ugpio import GpioDriverOfflineError
from kvmd.plugins.ugpio import mtviki


MS = 1_000_000


# ===== Protocol
@pytest.mark.parametrize("ms, port", [
    (20.67, 1), (40, 2), (60, 3), (80, 4), (99.48, 5), (119.19, 6), (140, 7), (160, 8),
    (10, None), (30, None), (110, None), (180, None), (200, None), (986, None), (0, None),
])
def test_decode_low(ms, port):
    assert mtviki.decode_low(int(ms * MS)) == port


def test_port_filter_needs_two_equal_readings():
    pf = mtviki.PortFilter()
    assert [pf.feed(p) for p in [6, 6, 6, 1, 6, 6]] == [None, 6, 6, None, None, 6]


def test_port_filter_resets_on_garbage():
    pf = mtviki.PortFilter()
    assert [pf.feed(p) for p in [6, None, 6, 6]] == [None, None, None, 6]


def test_command_pulses():
    assert mtviki.command_pulses(6) == [(False, 0.02), (True, 0.02), (False, pytest.approx(0.12))]
    assert mtviki.command_pulses(1)[-1] == (False, pytest.approx(0.02))


@pytest.mark.parametrize("port", [0, 9, -1])
def test_command_pulses_range(port):
    with pytest.raises(ValueError):
        mtviki.command_pulses(port)


# ===== Interlock
def _make_lun(root, lun, path):
    lun_path = root / "functions/mass_storage.usb0" / lun
    lun_path.mkdir(parents=True)
    (lun_path / "file").write_text(path)


def test_media_attached(tmp_path):
    assert not mtviki.media_attached(str(tmp_path))
    _make_lun(tmp_path, "lun.0", "\n")
    assert not mtviki.media_attached(str(tmp_path))
    _make_lun(tmp_path, "lun.1", "/var/lib/kvmd/msd/x.iso\n")
    assert mtviki.media_attached(str(tmp_path))


# ===== Driver
class _Config:
    device = "/dev/null"
    status_pin = 23
    command_pin = 24
    status_timeout = 0.3

    def __init__(self, gadget):
        self.gadget = str(gadget)


class _Notifier:
    def notify(self, *_):
        pass


def _run(tmp_path, scenario, port, reported="commanded"):
    """`reported` is what the switch reports after a command."""
    sent = []

    async def main():
        plugin = mtviki.Plugin("mtviki", _Notifier(), _Config(tmp_path))

        def send(pulses):
            sent.append(pulses)
            new = (round(pulses[-1][1] / 0.02) if reported == "commanded" else reported)
            for _ in range(2):
                plugin_loop.call_soon_threadsafe(plugin._on_reading, new)

        plugin_loop = asyncio.get_running_loop()
        plugin._send = send
        for _ in range(2):
            plugin._on_reading(port)
        await scenario(plugin)

    asyncio.run(main())
    return sent


def test_read_known_port(tmp_path):
    async def scenario(plugin):
        assert await plugin.read("6")
        assert not await plugin.read("1")
    _run(tmp_path, scenario, 6)


def test_unknown_port_is_offline_and_sends_nothing(tmp_path):
    async def scenario(plugin):
        with pytest.raises(GpioDriverOfflineError):
            await plugin.read("6")
        with pytest.raises(GpioDriverOfflineError):
            plugin.check_write("6")
        with pytest.raises(GpioDriverOfflineError):
            await plugin.write("6", True)
    assert _run(tmp_path, scenario, None) == []


def test_media_blocks_switching(tmp_path):
    _make_lun(tmp_path, "lun.0", "/x.iso")

    async def scenario(plugin):
        with pytest.raises(mtviki.MtVikiMediaError):
            plugin.check_write("1")
        with pytest.raises(mtviki.MtVikiMediaError):
            await plugin.write("1", True)
        assert await plugin.read("6")
    assert _run(tmp_path, scenario, 6) == []


def test_switch(tmp_path):
    async def scenario(plugin):
        await plugin.write("1", True)
        assert await plugin.read("1")
    assert len(_run(tmp_path, scenario, 6)) == 1


def test_write_false_and_same_port_send_nothing(tmp_path):
    async def scenario(plugin):
        await plugin.write("1", False)
        await plugin.write("6", True)
        assert await plugin.read("6")
    assert _run(tmp_path, scenario, 6) == []


def test_mismatch_shows_measured_port(tmp_path):
    async def scenario(plugin):
        with pytest.raises(mtviki.MtVikiSwitchError):
            await plugin.write("1", True)
        assert await plugin.read("5")
    _run(tmp_path, scenario, 6, reported=5)


def test_silence_after_switch_is_offline(tmp_path):
    async def scenario(plugin):
        with pytest.raises(mtviki.MtVikiSwitchError):
            await plugin.write("1", True)
        with pytest.raises(GpioDriverOfflineError):
            await plugin.read("6")
    _run(tmp_path, scenario, 6, reported=None)


def test_switches_are_serialized(tmp_path):
    async def scenario(plugin):
        await asyncio.gather(plugin.write("1", True), plugin.write("5", True))
        assert await plugin.read("5")
    assert [p[-1][1] for p in _run(tmp_path, scenario, 6)] == [pytest.approx(0.02), pytest.approx(0.1)]
