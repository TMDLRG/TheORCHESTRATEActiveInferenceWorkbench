"""Every authored slash command is filed under, and cites, the right chapter.

Several commands were written against chapter titles the book does not have
("Ch 9 - The Brain and Anatomy" for Model-Based Data Analysis, "Ch 3 - Hidden
States and Belief", "Ch 6 - Action and Planning as Inference"), so their
content sat under chapters that do not cover it. The reference here is the
app itself: the chapter catalogue `book/chapters.ex` (titles and figures) and
the equation registry `equations.ex` (equation numbers)."""
from __future__ import annotations

import re
from pathlib import Path

import yaml

SEED = Path(__file__).resolve().parents[1]
REPO = SEED.parents[1]
CHAPTERS_EX = REPO / "active_inference/apps/workbench_web/lib/workbench_web/book/chapters.ex"
EQUATIONS_EX = REPO / "active_inference/apps/active_inference_core/lib/active_inference_core/equations.ex"

#: The chapter each command's content belongs to (by the book's contents), or
#: None for a command that serves any chapter. Every authored command is listed.
COMMAND_CHAPTER: dict[str, int | None] = {
    "ch1-big-idea": 1, "ch1-map": 1, "ch1-preview": 1, "ch1-quiz": 1,
    "bayes": 2, "bayes-absence": 2, "bayes-odds": 2, "ch2-chip": 2,
    "ch3-act": 3,  # 3.5: behaviour from beliefs, not from a value function
    "eq-419": 4, "pomdp": 4, "ch4-forge": 4,  # 4.4.1 POMDPs, 4.5.1 eq. 4.19
    "ch5-pc": 5, "ch5-tower": 5, "ch5-fig55": 5,
    "ch5-anatomy": 5,  # 5.2 microcircuits (figure 5.1)
    "ch5-neuromod": 5,  # 5.5 neuromodulation
    "ch6-hidden": 6, "ch6-concept": 6,  # 6.5.1, the multimodal jumping frog (figure 6.2)
    "ch7-learn": 7, "ch7-pomdp": 7,
    "ch7-plan": 7,  # 7.3 decision-making and planning as inference
    "ch8-continuous": 8, "ch8-forge-continuous": 8,
    "ch10-unified": 10, "ch10-misconception": 10,
    "eq": None, "eq-intuition": None, "eq-compare": None, "eq-units": None,
    "bayes-chips": None, "pomdp-belief": None, "forge-eq": 4, "tower-level": None,
    "anatomy-fig55": 5, "atlas-slider": None, "frog-multimodal": None,
    "plan-day": None, "check-understanding": None,
}

#: Other chapters a command may name besides its own.
ALSO_CITES = {"ch8-continuous": {4}}

CHAPTER_REF = r"\b(?:Ch|Chapter)\.?\s*(\d+)\b"
FIGURE_REF = r"\bFig(?:ure)?\.?\s*(\d+)\.(\d+)\b"
EQUATION_REF = r"\bEq(?:uation)?\.?\s*(\d+|[AB])\.(\d+)\b"


def catalogue() -> dict[int, tuple[str, set[str]]]:
    """{chapter number: (title, figure numbers)} from chapters.ex."""
    src = CHAPTERS_EX.read_text(encoding="utf-8")
    raw = src.split("@raw_chapters [", 1)[1].split("\n  ]\n", 1)[0]
    out = {}
    for entry in raw.split("%{")[1:]:
        num = int(re.search(r"\bnum:\s*(\d+),", entry)[1])
        title = re.search(r'\btitle:\s*"([^"]+)"', entry)[1]
        figures = re.search(r"\bfigures:\s*(?:~w\(([^)]*)\)|\[\])", entry)
        out[num] = (title, set((figures[1] or "").split()))
    return out


def equation_numbers() -> set[str]:
    return set(re.findall(r'equation_number:\s*"([^"]+)"', EQUATIONS_EX.read_text(encoding="utf-8")))


def authored_commands(cfg: dict) -> list[tuple[str, dict, str]]:
    """(command, its group, its prompt) for every authored command."""
    out = []
    for g in cfg.get("groups") or []:
        for i, p in enumerate(g.get("prompts") or []):
            command = p.get("command") or (i == 0 and g.get("command"))
            if command:
                out.append((command, g, p["prompt"]))
    return out


def problems(cfg: dict, chapters: dict, equations: set[str]) -> list[str]:
    """What is wrong with the chapters ``cfg``'s commands are filed under or cite."""
    out = []
    for command, group, prompt in authored_commands(cfg):
        if command not in COMMAND_CHAPTER:
            out.append(f"{command}: not in COMMAND_CHAPTER; say which chapter it belongs to")
            continue
        ch = COMMAND_CHAPTER[command]
        named = re.match(r"ch(\d+)-", command)
        if named and int(named[1]) != ch:
            out.append(f"{command}: named for chapter {named[1]}, belongs to chapter {ch}")
        if group.get("category") == "chapter":
            want = f"Ch {ch} - {chapters[ch][0]}" if ch in chapters else None
            if group["name"] != want:
                out.append(f"{command}: in group {group['name']!r}, want {want!r}")
        cited = {int(n) for n in re.findall(CHAPTER_REF, prompt)}
        allowed = ({ch} if ch is not None else set()) | ALSO_CITES.get(command, set())
        if cited - allowed:
            out.append(f"{command}: cites chapter(s) {sorted(cited - allowed)}, belongs to chapter {ch}")
        for major, minor in re.findall(FIGURE_REF, prompt):
            fig = f"{major}.{minor}"
            if int(major) not in chapters or fig not in chapters[int(major)][1]:
                out.append(f"{command}: figure {fig} is not in chapters.ex")
            elif ch is not None and int(major) != ch:
                out.append(f"{command}: figure {fig} is chapter {major}'s, command is chapter {ch}'s")
        for major, minor in re.findall(EQUATION_REF, prompt):
            if f"{major}.{minor}" not in equations:
                out.append(f"{command}: eq. {major}.{minor} has no registry record")
    return out


def test_the_catalogue_is_read_whole():
    chapters = catalogue()
    assert sorted(chapters) == list(range(11))
    assert chapters[9][0] == "Model-Based Data Analysis"
    assert "5.5" in chapters[5][1] and "6.2" in chapters[6][1]
    assert {"4.19", "7.4", "B.42"} <= equation_numbers()


def test_every_command_is_filed_under_and_cites_its_chapter():
    cfg = yaml.safe_load((SEED / "prompts.yaml").read_text(encoding="utf-8"))
    commands = [c for c, _, _ in authored_commands(cfg)]
    assert sorted(commands) == sorted(COMMAND_CHAPTER), "COMMAND_CHAPTER lists every command, no more"
    assert len(commands) == 39
    assert problems(cfg, catalogue(), equation_numbers()) == []


def test_the_shipped_command_groups_carry_the_catalogue_titles():
    chapters = catalogue()
    cfg = yaml.safe_load((SEED / "prompts.generated.yaml").read_text(encoding="utf-8"))
    seen = {}
    for g in cfg["groups"]:
        m = re.match(r"Ch (\d+) - (.+?)(?: / (.+))?$", g["name"])
        if g.get("category") == "chapter" and m:
            num, title, command = int(m[1]), m[2], m[3]
            assert title == chapters[num][0], g["name"]
            if command:
                assert COMMAND_CHAPTER[command] == num, g["name"]
                seen[command] = num
    authored = yaml.safe_load((SEED / "prompts.yaml").read_text(encoding="utf-8"))
    want = {c: COMMAND_CHAPTER[c] for c, g, _ in authored_commands(authored) if g.get("category") == "chapter"}
    assert seen == want and len(seen) == 26


def test_the_check_catches_the_old_mistakes():
    """The titles and placements fixed here would each be reported."""
    old = {"groups": [
        {"name": "Ch 9 - The Brain and Anatomy", "category": "chapter", "prompts": [
            {"command": "ch5-anatomy", "prompt": "Objective: map the unit (Fig 5.5) onto the microcircuits of Ch 9."}]},
        {"name": "Ch 6 - A Recipe for Designing Active Inference Models", "category": "chapter", "prompts": [
            {"command": "ch7-plan", "prompt": "Objective: summarise Ch 6's planning as inference."}]},
        {"name": "Lab Starters", "category": "labs", "prompts": [
            {"command": "anatomy-fig55", "prompt": "Objective: name the neuron types in Fig 5.5, citing Ch 9."},
            {"command": "forge-eq", "prompt": "Objective: show each term of Eq 4.99."}]},
    ]}
    found = problems(old, catalogue(), equation_numbers())
    assert any("ch5-anatomy: in group 'Ch 9 - The Brain and Anatomy'" in p for p in found)
    assert any("ch5-anatomy: cites chapter(s) [9]" in p for p in found)
    assert any("ch7-plan: in group" in p for p in found)
    assert any("ch7-plan: cites chapter(s) [6]" in p for p in found)
    assert any("anatomy-fig55: cites chapter(s) [9]" in p for p in found)
    assert any("forge-eq: eq. 4.99 has no registry record" in p for p in found)
    # A command named for one chapter and filed under another.
    renamed = {"groups": [{"name": "Ch 5 - Message Passing and Neurobiology", "category": "chapter",
                           "prompts": [{"command": "ch9-anatomy", "prompt": "x"}]}]}
    assert problems(renamed, catalogue(), equation_numbers()) == [
        "ch9-anatomy: not in COMMAND_CHAPTER; say which chapter it belongs to"
    ]
