#!/usr/bin/env python3
"""Mutation table for pane_plain.py: --tasks (T) and when a box is empty (E) (perturb-pane-plain-tasks.sh, by hand).
usage: mutants-pane-plain-tasks.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

M = [
    ("T1-whole-pane-scanned", "    for w in wholes[bottom + 1:]:\n        m = BG_TASKS.search(w)", "    for w in wholes:\n        m = BG_TASKS.search(w)"),
    ("T2-no-frame-still-scanned", '    if box is None:\n        return ""\n    bottom = min(', '    if box is None:\n        box = 0\n    bottom = min('),
    ("T3-singular-shell-lost", r"(shells?|background", r"(shells|background"),
    ("T4-background-tasks-lost", r"background (?:tasks?|shells?|agents?))", r"background (?:shells?|agents?))"),
    ("T5-kind-not-normalised", 'return f"{m.group(1)} {m.group(2).lower()}"', 'return f"{m.group(1)} {m.group(2)}"'),
    ("T6-mode-not-wired", '        elif mode == "--tasks":\n            state = tasks(data)', '        elif mode == "--tasks":\n            pass'),
    ("T7-typed-box-text-counts", "    for w in wholes[bottom + 1:]:", "    for w in wholes[box:]:"),
    ("T8-mode-rejected", '"--busy", "--tasks"):\n        print(', '"--busy"):\n        print('),
    ("E1-only-the-prompt-line-read", "        if not typed and not ghost:\n            typed, ghost, written = rest_of_box", "        if False:\n            typed, ghost, written = rest_of_box"),
    ("E2-another-prompt-below-ignored", '"none" if foreign_below(wholes, box) else "empty"', '"empty"'),
    ("E3-lines-above-the-prompt-line-skipped", "    for i in range(top + 1, bottom):\n        if i == box:", "    for i in range(box, bottom):\n        if i == box:"),
    ("E4-prompt-looking-line-not-written", "        written = written or bool(normal)\n", "        written = written or bool(normal and not is_prompt(wholes[i]))\n"),
    ("E5-faint-rest-lost", "        if faint:\n            dim.append(faint)\n", ""),
    ("E6-one-space-is-a-footer", 'not w.startswith("  ")', 'not w.startswith(" ")'),
    ("E7-blank-line-is-foreign", 'any(w.strip() and not w.startswith("  ")', 'any(not w.startswith("  ")'),
    ("E8-foreign-hides-typed-text", '"typed" if written else "ghost" if ghost else "none" if foreign_below(wholes, box) else', '"none" if foreign_below(wholes, box) else "typed" if written else "ghost" if ghost else'),
    ("E9-nbsp-is-text", "(part.strip(PAD) for part in split_line(raws[i]))", '(part.strip(" ") for part in split_line(raws[i]))'),
    ("E10-a-sent-echo-is-a-draft", "        if sent_echo(raws[i]): ", "        if False: "),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, _, _ in M:
            print(n)
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, old, new = M[i]
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
