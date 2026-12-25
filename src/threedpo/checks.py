"""What a check reports, and the error for a design that cannot be built at all."""

from dataclasses import dataclass


class DesignError(Exception):
    kind = "build"


@dataclass
class Check:
    name: str
    status: str  # "ok", "warn" or "fail"
    detail: str


def passed(good: bool, name: str, yes: str, no: str) -> Check:
    return Check(name, "ok" if good else "fail", yes if good else no)
