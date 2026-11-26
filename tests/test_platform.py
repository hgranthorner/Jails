"""Static #if on OS/CPU: only the branch for the platform Jails runs on is in scope."""

import subprocess
import sys

from run import test

WINDOWS = sys.platform == "win32"


def definition_files(s, marker):
    return [rel for rel, _ in s.definitions(s.at("main.jai", marker))]


@test("platform")
def only_the_current_platform_branch_is_loaded(s):
    expected = "windows_only.jai" if WINDOWS else "other_os.jai"
    assert definition_files(s, "platform") == [expected]
    names = [x["location"]["uri"].rsplit("/", 1)[-1] for x in s.request("workspace/symbol", {"query": "platform_name"})]
    assert names == [expected], names


@test("platform")
def compound_conditions_are_evaluated(s):
    expected = [] if WINDOWS else ["unix_only.jai"]
    assert definition_files(s, "unix") == expected


@test("platform")
def unknown_conditions_stay_active(s):
    assert definition_files(s, "flagged") == ["flagged.jai"]


@test("platform", slow=True)
def platform_fixture_compiles(s):
    r = subprocess.run(["jai", "main.jai"], cwd=s.fixture.root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
