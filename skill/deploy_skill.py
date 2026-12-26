"""Create or update the Coworker skill deep_clone_record in a Salesforce org.

Uses the login the Salesforce CLI already has. Needs Python 3.9 or later and no extra packages.
It makes the same REST calls as Skill Builder: save the skill, then publish it.

  python skill/deploy_skill.py -o <org alias>            create or update the skill
  python skill/deploy_skill.py -o <org alias> --dry-run  only say what would change
  python skill/deploy_skill.py -o <org alias> --add      also add it to your My Skills
"""
import argparse
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
API = "v68.0"
BODY_LIMIT = 3350  # a longer skill makes Coworker slower; its turns time out at 90 seconds


def cli():
    """On Windows the sf.cmd launcher breaks arguments that contain &, so call its node directly."""
    base = os.path.join(os.environ.get("LOCALAPPDATA", ""), "sf", "client")
    if os.path.isdir(base):
        vers = [d for d in os.listdir(base) if d[:1].isdigit()]
        vers.sort(key=lambda v: [int(x) if x.isdigit() else 0 for x in v.split("-")[0].split(".")])
        for v in reversed(vers):
            node, run = (os.path.join(base, v, "bin", f) for f in ("node.exe", "run.js"))
            if os.path.exists(node) and os.path.exists(run):
                return [node, run]
    exe = shutil.which("sf")
    if not exe:
        sys.exit("Salesforce CLI (sf) not found")
    return [exe]


def rest(org, method, path, body=None):
    """Returns (HTTP status, parsed JSON or text)."""
    args = cli() + ["api", "request", "rest", f"services/data/{API}/{path}", "--method", method, "--include", "-o", org]
    tmp = None
    if body is not None:
        fd, tmp = tempfile.mkstemp(suffix=".json")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(body, fh, ensure_ascii=False)
        args += ["--header", "Content-Type:application/json", "--body", "@" + tmp]
    try:
        p = subprocess.run(args, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=180)
    finally:
        if tmp:
            os.remove(tmp)
    if not p.stdout.startswith("HTTP/"):
        sys.exit(f"sf failed: {(p.stderr or p.stdout).strip()[:500]}")
    lines = p.stdout.split("\n")
    status, i = int(lines[0].split()[1]), 1
    while i < len(lines) and re.match(r"^[A-Za-z0-9-]+: ", lines[i]):
        i += 1
    text = "\n".join(lines[i:]).strip()
    try:
        return status, json.loads(text) if text else None
    except ValueError:
        return status, text


def check(ok, what, status, reply):
    if not ok:
        sys.exit(f"{what} failed ({status}): {str(reply)[:500]}")


def parse(text):
    """SKILL.md -> (front matter, inputs, body). The front matter is a small fixed shape, read by hand."""
    if not text.startswith("---\n") or "\n---\n" not in text[4:]:
        return {}, {}, text
    head, body = text[4:].split("\n---\n", 1)
    fm, inputs, cur, in_args = {}, {}, None, False
    for line in head.split("\n"):
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip(" "))
        key, _, val = line.strip().partition(":")
        val = val.strip().strip('"')
        if indent == 0:
            in_args = key == "arguments"
            fm[key] = val
        elif in_args and indent == 2:
            cur, inputs[key] = key, "string"
        elif in_args and indent == 4 and key == "type":
            inputs[cur] = val
    return fm, inputs, body.lstrip("\n")


def values(d):
    return {"valueMap": {k: {"value": v} for k, v in d.items()}}


def stored_text(raw):
    """Template records return text HTML-escaped with JSON escapes inside."""
    s = html.unescape(raw or "")
    if "\n" in s or "\\" not in s:
        return s
    try:
        return json.loads('"' + s + '"')
    except ValueError:
        return s.replace("\\n", "\n").replace('\\"', '"').replace("\\\\", "\\")


def current(org, dev):
    """(description, body, is published) of the skill in the org, or None."""
    st, t = rest(org, "GET", f"einstein/prompt-templates/{dev}")
    if st in (400, 404) and "NOT_FOUND" in str(t).upper():
        return None
    check(st == 200 and isinstance(t, dict) and "fields" in t, f"reading {dev}", st, t)
    versions = (t.get("childRelationships") or {}).get("GenAiPromptTemplateVersions") or []
    active = [v for v in versions if v["fields"].get("IsActiveVersion", {}).get("value")]
    if not active:
        return "", "", False
    fm, _, body = parse(stored_text(active[0]["fields"].get("Content", {}).get("value")))
    return fm.get("description", ""), body, True


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-o", "--org", required=True, help="alias or username of an org the Salesforce CLI is logged in to")
    ap.add_argument("--file", default=os.path.join(HERE, "deep-clone-record", "SKILL.md"))
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--add", action="store_true", help="add the skill to the My Skills list of the logged-in user")
    a = ap.parse_args()

    with open(a.file, encoding="utf-8") as fh:
        fm, inputs, body = parse(fh.read())
    name, desc = fm["name"], fm["description"]
    dev, label = name.replace("-", "_"), " ".join(w.capitalize() for w in name.split("-"))
    if len(body) > BODY_LIMIT:
        sys.exit(f"the skill text has {len(body)} characters, the limit is {BODY_LIMIT}")

    version = {"apiName": "GenAiPromptTemplateVersion",
               "fields": values({"Content": f'---\ndescription: "{desc}"\nagent: "{fm["agent"]}"\n---\n{body}',
                                 "Status": "Draft", "TemplateFormat": "Jinja"}),
               "childRelationships": {"childrenRecordList": [
                   {"apiName": "GenAiPromptTemplateInput",
                    "fields": values({"ApiName": i, "MasterLabel": i.replace("_", " ").capitalize(),
                                      "ReferenceName": f"Input.{i}", "Definition": "primitive://String",
                                      "IsRequired": False})} for i in inputs]}}
    now = current(a.org, dev)
    if now is None:
        outcome = "created"
    elif now[2] and now[0] == desc and now[1].strip() == body.strip():
        outcome = "unchanged"
    else:
        outcome = "changed"
    if a.dry_run:
        print(f"would be {outcome}: {dev}")
        return

    if outcome == "created":
        st, r = rest(a.org, "POST", "einstein/prompt-templates",
                     {"apiName": "GenAiPromptTemplate",
                      "fields": values({"MasterLabel": label, "DeveloperName": dev, "Description": desc,
                                        "Type": "einstein_gpt__aiSkill", "IsInternal": False}),
                      "childRelationships": {"childrenRecordList": [version]}})
        check(st in (200, 201) and isinstance(r, dict) and r.get("isSuccessful"), "creating the skill", st, r)
    elif outcome == "changed":
        # A published version cannot be edited, so a change is a new version.
        st, r = rest(a.org, "POST", f"einstein/prompt-templates/{dev}/versions", version)
        check(st in (200, 201) and isinstance(r, dict) and r.get("isSuccessful"), "saving a new version", st, r)
    if outcome != "unchanged":
        st, t = rest(a.org, "GET", f"einstein/prompt-templates/{dev}")
        check(st == 200, "reading the saved skill", st, t)
        vid = t["fields"]["LastCreatedVersionId"]["value"]
        st, r = rest(a.org, "PUT", f"einstein/prompt-templates/{dev}/versions/{vid}/status?action=activate&ignoreWarnings=true")
        check(st == 200 and isinstance(r, dict) and r.get("isSuccessful"), "publishing the skill", st, r)
    print(f"{outcome}: {dev}")

    if a.add or outcome == "changed":
        st, r = rest(a.org, "GET", f"einstein/ai-skills/{dev}")  # answers only for skills in My Skills
        if st == 404:
            if a.add:
                st, r = rest(a.org, "PUT", f"einstein/ai-skills/{dev}/my-library", {"action": "AddToLibrary"})
                check(st == 200, "adding to My Skills", st, r)
                print(f"added to My Skills: {dev}")
            return
        # Anything else than "there" or "not there" is an error: no silent success on a 403 or a 500.
        check(st == 200 and isinstance(r, dict), "reading My Skills", st, r)
        if html.unescape((r.get("frontMatter") or {}).get("description") or desc) != desc:
            # The name and description shown in the skill list are kept apart from the version text.
            st, r = rest(a.org, "PUT", f"einstein/ai-skills/{dev}", {"label": label, "description": desc})
            check(st == 200, "updating the description", st, r)
            print(f"description updated in My Skills: {dev}")
        if a.add:
            print(f"already in My Skills: {dev}")


if __name__ == "__main__":
    main()
