# Every VM test's limits (round 11), prepended to each testScript. The driver's own defaults let a
# stuck step sit for 15 minutes per wait, and forever for a command or a shutdown: one hang in
# pi4-boot-menu ran 75 minutes. Here: 8 min for a unit (a VM booting on the loaded Pi takes 2-4),
# 5 min for any other wait, 10 min for one command. Changeable at three levels: a call's own
# timeout= (wins), sos_limits(machine, timeout=60) below for the rest of a test, and globalTimeout in its .nix file.
import datetime as _sos_dt
import functools as _sos_ft

_sos_limits = {
    "wait_for_unit": 480,
    "wait_until_succeeds": 300, "wait_until_fails": 300,
    "wait_for_open_port": 300, "wait_for_closed_port": 300, "wait_for_file": 300,
    "wait_for_text": 300, "wait_for_console_text": 300, "wait_for_window": 300, "wait_for_x": 300,
    "wait_for_shutdown": 300,
    "succeed": 600, "fail": 600, "execute": 600,
}
for _sos_m in machines:
    for _sos_name, _sos_s in _sos_limits.items():
        _sos_f = getattr(_sos_m, _sos_name, None)
        if _sos_f is not None:
            setattr(_sos_m, _sos_name, _sos_ft.partial(_sos_f, timeout=_sos_dt.timedelta(seconds=_sos_s)))


def sos_limits(*on, timeout=None, **seconds):
    """Other limits from here on, for this test, in seconds. A call's own timeout= still wins.
        sos_limits(timeout=60)              every wait and command, every machine
        sos_limits(laptop, timeout=60)      ... on one machine
        sos_limits(wait_for_unit=900)       one kind of call only (names: _sos_limits above)"""
    if timeout is not None:
        seconds = {**{name: timeout for name in _sos_limits}, **seconds}
    for m in on or machines:
        for name, s in seconds.items():
            # (the usual names: skipped where a machine lacks one; any other name must exist: a typo errs)
            f = getattr(m, name, None) if name in _sos_limits else getattr(m, name)
            if f is not None:
                setattr(m, name, _sos_ft.partial(f, timeout=_sos_dt.timedelta(seconds=s)))
