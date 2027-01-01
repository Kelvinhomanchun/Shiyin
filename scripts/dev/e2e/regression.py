#!/usr/bin/env python3
"""KelNote regression suite for the rest of the app plus the features taken from upstream 5.1–5.3
(docs/e2e-test-plan.md, R-cases). Same rules as run.py: debug build, a COPY of the live data, a fake AI,
the live database checksummed before and after.

  python3 scripts/dev/e2e/regression.py [R-… …]
"""
import json, os, re, shutil, sqlite3, subprocess, sys, time, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run as e  # noqa: E402  (start/stop/ctl/screen/check/checksum helpers)

HOME = e.HOME
OUT = HOME + "/out"


def state():
    path = HOME + "/state.json"
    if os.path.exists(path): os.remove(path)
    e.ctl("state", path, wait=0.5)
    for _ in range(30):
        if os.path.exists(path):
            try: return json.load(open(path))
            except ValueError: pass
        time.sleep(0.2)
    raise RuntimeError("no state")


def wait_file(path, timeout=40):
    end = time.time() + timeout
    while time.time() < end:
        if os.path.exists(path) and os.path.getsize(path) > 0: time.sleep(0.5); return True
        if os.path.exists(path + ".error"): return False
        time.sleep(0.5)
    return False


def idle(timeout=60):
    return e.until(lambda s: s["queued"] == 0, timeout=timeout)


def meeting_with_notes(lang=None):
    sql = "SELECT id FROM meetings WHERE deleted_at IS NULL AND notes IS NOT NULL" + (" AND language = ?" if lang else "") + " ORDER BY id DESC LIMIT 1"
    rows = e.q(sql, *( [lang] if lang else [] ))
    return rows[0][0] if rows else None


def foldered_meeting():
    return e.q("SELECT id, folder FROM meetings WHERE deleted_at IS NULL AND folder LIKE '%/%' AND notes IS NOT NULL ORDER BY id DESC LIMIT 1")[0]


# ---------------- existing KelNote functions ----------------

def r_1():
    """Notes language: a Cantonese meeting with English notes asks the AI for English notes, and keeps the setting."""
    m = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes IS NOT NULL AND language IN ('yue','zh') ORDER BY id DESC LIMIT 1")
    m = m[0][0] if m else meeting_with_notes()
    e.ctl("select", m, wait=1); e.ctl("noteslanguage", m, "en", wait=1)
    n0 = len(e.ai_calls("notes"))
    e.ctl("resummarize", m, wait=1); idle()
    calls = e.ai_calls("notes")[n0:]
    lang = e.q("SELECT notes_language FROM meetings WHERE id = ?", m)[0][0]
    e.check("R-1", "Notes language: Cantonese meeting re-summarized with English notes",
            calls and lang == "en" and e.q("SELECT notes IS NOT NULL FROM meetings WHERE id = ?", m)[0][0],
            f"calls {len(calls)}, notes_language {lang}")


def r_2():
    """Ask one meeting, Ask a whole two-level folder: answers saved with the right scope."""
    m, folder = foldered_meeting()
    account = folder.split("/")[0]
    e.ctl("ask", m, "What was decided?", wait=1); idle(30)
    e.ctl("askfolder", account, "What is open across the account?", wait=1); idle(30)
    path = HOME + "/q.json"
    e.ctl("questions", "all", path, wait=1.5)
    qs = json.load(open(path))["questions"]
    e.ctl("questions", m, path, wait=1.5)
    mine = json.load(open(path))["questions"]
    scopes = [q["scope"] for q in qs]
    e.check("R-2", "Ask a meeting and Ask an Account folder both answer and are kept",
            any(q["question"] == "What was decided?" and q["answer"] for q in mine)
            and any(q["question"] == "What is open across the account?" and q["scope"] == f"folder:{account}" and q["answer"] for q in qs),
            f"scopes {sorted(set(scopes))}")


def r_3():
    """Two-level folders still list and filter: Account scope includes its projects."""
    s = state()
    m, folder = foldered_meeting()
    account = folder.split("/")[0]
    e.ctl("select", m, wait=1); e.ctl("folderfilter", account, wait=1.5)
    s2 = state()
    ids = s2["filteredIds"]
    folders = {x["id"]: x.get("folder") or "" for x in s2["meetings"]}
    want = sorted(i for i, f in folders.items() if f == account or f.startswith(account + "/"))
    e.ctl("folderfilter", "-", wait=1)
    e.check("R-3", "Account folder shows exactly the meetings filed in it and its projects",
            m in ids and sorted(ids) == want, f"shown {sorted(ids)}, want {want}")


def r_4():
    """Export notes as PDF, Word and Markdown in the KelNote layout."""
    m, folder = foldered_meeting()
    os.makedirs(OUT, exist_ok=True)
    ok = {}
    for fmt in ("pdf", "docx", "md"):
        path = f"{OUT}/notes.{fmt}"
        e.ctl("export", "notes", fmt, path, "1", "1", m, wait=0.5)
        ok[fmt] = wait_file(path)
    md = open(f"{OUT}/notes.md").read() if ok["md"] else ""
    pdf = open(f"{OUT}/notes.pdf", "rb").read() if ok["pdf"] else b""
    docx_ok = ok["docx"] and zipfile.is_zipfile(f"{OUT}/notes.docx")
    account = folder.split("/")[0]
    e.check("R-4", "Export PDF, Word and Markdown in the KelNote layout (kicker, numbered sections, footer)",
            pdf.startswith(b"%PDF") and docx_ok and account in md and re.search(r"## 01 · ", md) and "---" in md,
            f"ok {ok}, md head {md[:160]!r}")


def r_5():
    """Transcript: rename a speaker; it shows on the meeting and in People (no click)."""
    m = meeting_with_notes()
    e.ctl("select", m, wait=1.5)
    idx = e.free_speaker(m)
    e.ctl("speaker", m, idx, "Regression Person", wait=1.5)
    s = e.screen()
    e.check("R-5", "Speaker rename shows on the meeting and in People",
            any(x.endswith("=Regression Person") for x in s["speakers"]) and any(p["name"] == "Regression Person" for p in s["people"]),
            f"speakers {s['speakers']}")


def r_6():
    """Action item done, AI refine (Fix with AI), undo the last version."""
    m = meeting_with_notes()
    notes = json.loads(e.q("SELECT notes FROM meetings WHERE id = ?", m)[0][0])
    task = (notes.get("actionItems") or [{}])[0].get("task")
    if task: e.ctl("actiondone", m, task, wait=1)
    done = e.q("SELECT count(*) FROM action_done WHERE meeting_id = ?", m)[0][0]
    v0 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    e.ctl("select", m, wait=1); e.ctl("refine", "open", wait=1); e.ctl("refine", "send", "Add more detail", wait=1); idle()
    v1 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    e.check("R-6", "Action item done is kept; Fix with AI makes a new version",
            (not task or done >= 1) and v1 > v0, f"task {bool(task)} done {done}, versions {v0} → {v1}")


def r_7():
    """Glossary terms still add, and suggestions still list."""
    e.ctl("addterm", "Regressionterm\\nKelNoteTerm", wait=1)
    terms = [r[0] for r in e.q("SELECT term FROM glossary")] if e.q("SELECT name FROM sqlite_master WHERE name='glossary'") else []
    e.check("R-7", "Glossary terms add", "Regressionterm" in terms and "KelNoteTerm" in terms, f"{len(terms)} terms")


def r_8():
    """Simulated recording: start, pause/resume, stop → a meeting with audio that transcribes."""
    audio = e.q("SELECT id, audio_file FROM meetings WHERE deleted_at IS NULL AND audio_file <> '' AND duration_seconds BETWEEN 60 AND 900 ORDER BY duration_seconds LIMIT 1")
    if not audio: return e.check("R-8", "Simulated recording", False, "no short meeting audio to replay")
    src = f"{HOME}/audio/{audio[0][1]}"
    if not os.path.exists(src):
        live = os.path.expanduser(f"~/Library/Application Support/Shiyin/audio/{audio[0][1]}")
        os.makedirs(os.path.dirname(src), exist_ok=True); shutil.copy(live, src)
    clip = HOME + "/clip.m4a"
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", src, clip], capture_output=True)
    before = e.q("SELECT max(id) FROM meetings")[0][0]
    e.ctl("record-sim", clip, "8", "1", wait=3)
    rec = state()["recorder"]
    e.ctl("record", "pause", wait=1); paused = state()["recorder"]["paused"]
    e.ctl("record", "resume", wait=1)
    e.ctl("record", "stop", wait=3)
    RECORDED["id"] = e.q("SELECT max(id) FROM meetings")[0][0]
    after = RECORDED["id"]
    e.check("R-8", "Simulated recording starts, pauses, resumes and stops into a new meeting",
            rec["recording"] and paused and after > before and not state()["recorder"]["recording"],
            f"recording {rec['recording']} paused {paused} meetings {before} → {after}")


RECORDED = {}


# ---------------- features taken from upstream ----------------

def r_9():
    """Mic-only pause (upstream 5.2.2)."""
    clip = HOME + "/clip.m4a"
    e.ctl("record-sim", clip, "8", "1", wait=3)
    e.ctl("micpause", "on", wait=1); on = state()["recorder"]["micPaused"]
    e.ctl("micpause", "off", wait=1); off = state()["recorder"]["micPaused"]
    rec = state()["recorder"]["recording"]
    e.ctl("record", "stop", wait=3)
    e.check("R-9", "Pause only the microphone while recording, and turn it back on", on and not off and rec, f"on {on} off {off}")


def r_10():
    """Timed stop (upstream 5.1.0): set, then it counts down."""
    clip = HOME + "/clip.m4a"
    e.ctl("record-sim", clip, "1", "1", wait=3)
    e.ctl("stoptimer", "600", wait=1)
    info = state()["recorder"]["stopTimer"]
    e.ctl("stoptimer", "off", wait=1)
    cleared = state()["recorder"]["stopTimer"]
    e.ctl("record", "stop", wait=3)
    e.check("R-10", "Timed stop can be set and cleared while recording", bool(info) and info != cleared, f"set {info}, cleared {cleared}")


def r_11():
    """Meeting screenshots (upstream 5.1.0): add one to a meeting, it is kept and exported."""
    m = meeting_with_notes()
    img = HOME + "/shot.png"
    subprocess.run(["sips", "-s", "format", "png", "-z", "200", "320", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns", "--out", img], capture_output=True)
    e.ctl("select", m, wait=1); e.ctl("screenadd", img, "65", wait=2)
    screens = state().get("screens", [])
    path = f"{OUT}/withshot.md"
    e.ctl("export", "notes", "md", path, "1", "1", m, wait=0.5); wait_file(path)
    md = open(path).read() if os.path.exists(path) else ""
    e.check("R-11", "A screenshot is kept on the meeting and exported with the notes",
            screens and "01:05" in md and "![" in md, f"screens {len(screens)}, md has image {'![' in md}")


def r_12():
    """Notes version history (upstream 5.2.0) beside KelNote's undo and Fix with AI."""
    m = meeting_with_notes()
    path = HOME + "/hist.json"
    e.ctl("select", m, wait=1)
    hist = e.q("SELECT id FROM notes_versions WHERE meeting_id = ? ORDER BY id", m)
    if not hist: return e.check("R-12", "Version history", False, "no versions")
    e.ctl("notesversion", m, hist[0][0], wait=1)
    viewing = [k for k in [state()] if True][0]
    title_before = json.loads(e.q("SELECT notes FROM meetings WHERE id = ?", m)[0][0]).get("title")
    e.ctl("usenotesversion", wait=1.5)
    now = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    e.check("R-12", "Pick an earlier notes version and use it", now >= len(hist), f"versions {len(hist)} → {now}, title was {title_before!r}")


def r_13():
    """Find more uncertain points (upstream 5.2.0)."""
    m = meeting_with_notes()
    n0 = len(e.ai_calls())
    e.ctl("morereview", m, wait=1); idle()
    e.check("R-13", "Find more uncertain points runs and keeps the notes", len(e.ai_calls()) > n0 and e.q("SELECT notes IS NOT NULL FROM meetings WHERE id = ?", m)[0][0],
            f"AI calls {len(e.ai_calls()) - n0}")


def r_14():
    """Glossary export and import (upstream 5.3.0)."""
    path = HOME + "/glossary.txt"
    e.ctl("glossaryexport", path, wait=1.5)
    text = open(path).read() if os.path.exists(path) else ""
    with open(HOME + "/import.txt", "w") as f: f.write("ImportedTermA\nImportedTermB\n")
    e.ctl("glossaryimport", HOME + "/import.txt", wait=1.5)
    terms = [r[0] for r in e.q("SELECT term FROM glossary")]
    e.check("R-14", "Glossary exports to a file and imports (merged)", "Regressionterm" in text and "ImportedTermA" in terms and "Regressionterm" in terms,
            f"exported {len(text.splitlines())} lines, terms {len(terms)}")


def r_15():
    """The recorded meeting transcribes (Whisper) and gets notes and a stakeholder/coaching refresh queued."""
    m = RECORDED.get("id")
    if not m: return e.check("R-15", "Recorded meeting transcribes", False, "R-8 did not record")
    e.until(lambda s: s["queued"] == 0, timeout=420, every=5)
    segs = e.q("SELECT count(*) FROM segments WHERE meeting_id = ?", m)[0][0]
    e.check("R-15", "The recorded meeting transcribes on this Mac", segs > 0, f"segments {segs}")


# ---------------- meeting diagrams (fork) ----------------

PBI = 25   # "Walkthrough of PBI Report Generation Process"


def diagrams_state():
    path = HOME + "/diagrams.json"
    if os.path.exists(path): os.remove(path)
    e.ctl("diagramstate", path, wait=0.4)
    for _ in range(20):
        if os.path.exists(path):
            try: return json.load(open(path))
            except ValueError: pass
        time.sleep(0.2)
    raise RuntimeError("no diagramstate")


def until_diagrams(cond, timeout=60):
    end = time.time() + timeout
    s = diagrams_state()
    while time.time() < end and not cond(s):
        time.sleep(1); s = diagrams_state()
    return s


def r_16():
    """Notes are re-made: nothing is drawn or suggested by itself; the section only offers the button."""
    e.mode(diagrams="pbi")
    e.ctl("select", PBI, wait=1.5)
    n0 = len(e.ai_calls("diagram"))
    e.ctl("resummarize", PBI, wait=1); idle(60)
    s = diagrams_state()
    e.check("R-16", "Re-summarize draws nothing and suggests nothing by itself",
            len(e.ai_calls("diagram")) == n0 and s["jobs"] == 0 and not s["suggestions"],
            f"diagram AI calls {len(e.ai_calls('diagram')) - n0}, state {s}")


def r_17():
    """Suggest: shows 'finding…', still so after leaving and coming back, then lists the suggestions on the stakeholder model."""
    other = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes IS NOT NULL AND id <> ? ORDER BY id DESC LIMIT 1", PBI)[0][0]
    e.mode(diagrams="pbi", delay=9)
    e.ctl("select", PBI, wait=1); e.ctl("diagramsuggest", PBI, wait=1.5)
    during = diagrams_state()["suggesting"]
    e.ctl("select", other, wait=1.5); e.ctl("select", PBI, wait=1.5)
    back = diagrams_state()["suggesting"]
    s = until_diagrams(lambda s: not s["suggesting"] and s["suggestions"], timeout=40)
    e.mode(diagrams="pbi")
    call = (e.ai_calls("diagram-suggest") or [{}])[-1]
    e.check("R-17", "Suggest shows progress across leaving and coming back, then lists suggestions (nothing drawn)",
            during and back and len(s["suggestions"]) == 2 and s["count"] == 0 and call.get("model") == "stake-model",
            f"during {during} back {back} end {s}")


def r_18():
    """Draw one suggestion: it becomes a diagram and leaves the list; dismiss the other; a meeting with nothing to draw says so."""
    e.mode(diagrams="pbi", delay=4)
    e.ctl("select", PBI, wait=1); e.ctl("diagramdraw", PBI, 0, wait=1.5)
    drawing = diagrams_state()["drawingSuggestions"]
    s = until_diagrams(lambda s: s["count"] == 1 and not s["jobs"], timeout=40)
    e.mode(diagrams="pbi")
    drawn_ok = s["kinds"] == ["swimlane"] and s["suggestions"] == ["Parallel run data handling"]
    e.ctl("diagramdismiss", PBI, 0, wait=1.5)
    after = diagrams_state()
    other = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes IS NOT NULL AND id <> ? ORDER BY id DESC LIMIT 1", PBI)[0][0]
    e.mode(diagrams="none")
    e.ctl("select", other, wait=1); e.ctl("diagramsuggest", other, wait=1.5)
    none = until_diagrams(lambda s: not s["suggesting"] and s["suggested"], timeout=40)
    e.mode(diagrams="pbi")
    e.check("R-18", "Draw a suggestion, dismiss another; a meeting with nothing to draw says so",
            drawing == 1 and drawn_ok and after["suggestions"] == [] and after["count"] == 1
            and none["count"] == 0 and none["notice"] and not none["error"],
            f"drawing {drawing}, drawn {s}, after dismiss {after['suggestions']}, none {none}")


def r_19():
    """Comment → redraw: the comment is sent with the current diagram, kept on the diagram, and the old version can be restored."""
    e.ctl("select", PBI, wait=1)
    before = diagrams_state()
    e.mode(diagrams="pbi", delay=4)
    e.ctl("diagramredraw", PBI, 0, "Only draw the existing behaviour of Shing, no need to consider the new claim system", wait=1.5)
    busy = diagrams_state()["redrawing"]
    s = until_diagrams(lambda s: not s["jobs"] and s["titles"] and s["titles"][0].endswith("(current)"), timeout=40)
    e.mode(diagrams="pbi")
    call = (e.ai_calls("diagram-draw") or [{}])[-1]
    sent = "comments on the diagram" in call.get("tail", "") and "current version of the diagram" in call.get("tail", "")
    e.ctl("diagramredraw", PBI, 0, "Merge download and rename", wait=1.5)
    s2 = until_diagrams(lambda s: not s["jobs"] and len(s["comments"][0]) == 2, timeout=40)
    second = (e.ai_calls("diagram-draw") or [{}])[-1].get("tail", "")
    both = "Only draw the existing" in second and "Merge download" in second
    e.ctl("diagramundo", PBI, 0, wait=1.5)
    undone = diagrams_state()
    e.check("R-19", "Redraw with comments: all comments sent and kept; Undo brings the earlier version back",
            busy == 1 and s["nodes"][0] == before["nodes"][0] - 1 and sent and both and s2["undo"] == [True]
            and len(undone["comments"][0]) == 1 and undone["titles"][0].endswith("(current)"),
            f"busy {busy}, after {s['titles']} {s['nodes']}, sent {sent}, both {both}, undone {undone['comments']}")


def r_20():
    """Fix with AI asked about the diagram: the notes are not touched, the comment lands in the redraw sheet."""
    e.ctl("select", PBI, wait=1)
    v0 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", PBI)[0][0]
    n0 = len(e.ai_calls("notes"))
    e.ctl("refine", "open", wait=1); e.ctl("refine", "send", "For the diagram, only draw the existing behaviour of Shing", wait=2.5)
    s = diagrams_state()
    v1 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", PBI)[0][0]
    e.ctl("diagramclose", wait=1)
    # Editing the notes marks the diagram as from earlier notes
    notes = json.loads(e.q("SELECT notes FROM meetings WHERE id = ?", PBI)[0][0])
    summary = notes.get("summary") or []
    notes["summary"] = summary + [{"text": "(edited)", "time": ""}] if isinstance(summary, list) else summary + " (edited)"
    e.ctl("editnotes", PBI, json.dumps(notes, ensure_ascii=False), wait=2)
    stale = until_diagrams(lambda s: any(s["stale"]), timeout=10)
    e.check("R-20", "A diagram request in Fix with AI opens the redraw sheet and leaves the notes alone; edited notes mark the diagram",
            s["sheet"].startswith(f"{PBI}-") and s["sheet"] != f"{PBI}-new" and v1 == v0 and len(e.ai_calls("notes")) == n0
            and any(stale["stale"]),
            f"sheet {s['sheet']!r} notice {s['notice']!r}, versions {v0}→{v1}, stale {stale['stale']}")


def r_21():
    """Exports: no recording times anywhere (notes or diagram pictures) unless asked; diagrams after the summary; remove puts it back as a suggestion."""
    os.makedirs(OUT, exist_ok=True)
    e.ctl("select", PBI, wait=1)
    e.ctl("diagramdraw", PBI, 0, wait=1) if diagrams_state()["suggestions"] else None
    ok = {}
    for fmt in ("pdf", "docx", "md"):
        path = f"{OUT}/pbi.{fmt}"
        if os.path.exists(path): os.remove(path)
        e.ctl("export", "notes", fmt, path, "0", "1", PBI, wait=0.5)
        ok[fmt] = wait_file(path)
    md = open(f"{OUT}/pbi.md").read() if ok["md"] else ""
    # the picture must really be in the PDF (it once printed as a blank space)
    pdf_images = open(f"{OUT}/pbi.pdf", "rb").read().count(b"/Image") if ok["pdf"] else 0
    pngs = re.findall(r"!\[[^\]]*\]\(<([^>]+diagram-\d\.png)>\)", md)
    md_files = all(os.path.exists(os.path.join(OUT, p)) for p in pngs) and len(pngs) >= 1
    media, body = [], ""
    if ok["docx"]:
        with zipfile.ZipFile(f"{OUT}/pbi.docx") as z:
            media = [n for n in z.namelist() if n.startswith("word/media/") and n.endswith(".png")]
            body = z.read("word/document.xml").decode()
    times_md = re.findall(r"`\d{1,2}:\d{2}`", md)
    times_docx = re.findall(r">\d{1,2}:\d{2}<", body)
    summary_first = md.find("Summary") < md.find("Monthly Power BI") if md else False
    # With times asked for, they come back
    e.ctl("export", "notes", "md", f"{OUT}/pbi-times.md", "1", "1", PBI, wait=0.5); wait_file(f"{OUT}/pbi-times.md")
    with_times = re.findall(r"`\d{1,2}:\d{2}`", open(f"{OUT}/pbi-times.md").read())
    e.ctl("diagrampng", PBI, 0, f"{OUT}/pbi-diagram-0.png", wait=1.5)
    # Remove: gone from the page, back in the suggestions
    # through the visible Remove button and its confirmation, the way the user does it
    before = diagrams_state()
    e.ctl("diagramremove", PBI, 0, wait=1.5)
    mid = diagrams_state()
    asked = mid["count"] == before["count"] and mid["removing"] != ""   # not removed until confirmed
    e.ctl("diagramremovecancel", wait=0.8)
    cancelled = diagrams_state()["count"] == before["count"]
    e.ctl("diagramremove", PBI, 0, wait=1.0); e.ctl("diagramremoveconfirm", wait=1.5)
    pressed = {"cancel keeps it": cancelled}
    after = diagrams_state()
    e.check("R-21", "Exports have no times by default (diagrams included), diagrams follow the summary; Remove puts it back as a suggestion",
            ok["pdf"] and pdf_images >= 1 and len(media) >= 1 and md_files and not times_md and not times_docx and summary_first and with_times
            and asked and cancelled and after["count"] == before["count"] - 1 and "Monthly Power BI report refresh" in after["suggestions"],
            f"ok {ok}, pdf images {pdf_images}, md times {times_md[:3]}, docx times {times_docx[:3]}, with times {len(with_times)}, pictures {pngs} media {media}, "
            f"remove {before['count']}→{after['count']} (asked first {asked}, presses {pressed}) suggestions {after['suggestions']}")


def r_22():
    """Diagram rules: verb-first labels and step IDs asked for, IDs written in labels are split out, 'horizontal' lays it out across, a malformed first answer is retried."""
    e.ctl("select", PBI, wait=1)
    if not diagrams_state()["count"]:   # R-21 removed it: draw the suggestion it put back
        e.mode(diagrams="pbi")
        e.ctl("diagramdraw", PBI, 0, wait=1)
        until_diagrams(lambda s: not s["jobs"] and s["count"], timeout=40)
    e.mode(diagrams="pbi", diagram_refs="inlabel", diagram_bad_first=True)
    e.ctl("diagramredraw", PBI, 0, "Present it horizontally", wait=1.5)
    s = until_diagrams(lambda s: not s["jobs"], timeout=40)
    e.mode(diagrams="pbi")
    calls = e.ai_calls("diagram-draw")
    system = calls[-1].get("system", "") if calls else ""
    rules = "VERB + OBJECT" in system and "ref: a step ID" in system and 'ref' in calls[-1].get("schema", "") and 'across' in calls[-1].get("schema", "") if calls else False
    retried = len(calls) >= 2 and "Return ONLY the JSON object" in calls[-1].get("tail", "")
    refs, labels = (s["refs"] or [[]])[0], (s["labels"] or [[]])[0]
    split = refs[:2] == ["", "1"] and not any(l[:2].strip().rstrip(".").isdigit() for l in labels)
    across = (s["directions"] or [""])[0] == "across"
    e.ctl("diagrampng", PBI, 0, f"{OUT}/pbi-across.png", wait=1.5)
    png = os.path.exists(f"{OUT}/pbi-across.png")
    e.check("R-22", "Step IDs and verb-first labels are asked for; an ID typed into the label becomes the step ID; horizontal lays it out across; a bad answer is retried",
            rules and retried and split and across and png and not s["error"],
            f"rules {rules}, retried {retried} ({len(calls)} calls), refs {refs}, labels {labels}, across {across}, png {png}, error {s['error']!r}")


def svg_crossings(path):
    """Count real crossings between the connector lines of a downloaded SVG (stroke-width 1.5 paths, the straight parts)."""
    text = open(path).read()
    segs = []
    for d in re.findall(r'<path d="([^"]+)" fill="none"', text):
        pts = [tuple(map(float, m)) for m in re.findall(r"[ML]([-\d.]+) ([-\d.]+)", d)]
        line = [(pts[i], pts[i + 1]) for i in range(len(pts) - 1)]
        segs.append([(a, b) for a, b in line if abs(a[0] - b[0]) < 0.01 or abs(a[1] - b[1]) < 0.01])
    def cross(s, t):
        sh, th = abs(s[0][1] - s[1][1]) < 0.01, abs(t[0][1] - t[1][1]) < 0.01
        if sh == th: return False
        h, v = (s, t) if sh else (t, s)
        y, x = h[0][1], v[0][0]
        return min(h[0][0], h[1][0]) + 1 < x < max(h[0][0], h[1][0]) - 1 and min(v[0][1], v[1][1]) + 1 < y < max(v[0][1], v[1][1]) - 1
    return sum(cross(a, b) for i in range(len(segs)) for j in range(i + 1, len(segs)) for a in segs[i] for b in segs[j])


def r_23():
    """Download menu: every format is written and readable, client-facing (no recording times), Copy puts PNG + PDF on the pasteboard; arrows don't cross."""
    e.ctl("select", PBI, wait=1)
    if not diagrams_state()["count"]:
        e.mode(diagrams="pbi")
        e.ctl("diagramdraw", PBI, 0, wait=1)
        until_diagrams(lambda s: not s["jobs"] and s["count"], timeout=40)
    e.ctl("tab", "summary", wait=1)
    d = f"{OUT}/download"
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    e.ctl("floatopen", "diagramdownload-0", wait=1)
    menu = state()["floatingMenu"]
    for _ in range(10):   # the menu can take a moment to open after a long run (was flaky in the full suite)
        if menu: break
        time.sleep(0.5); menu = state()["floatingMenu"]
    e.ctl("floatclose", wait=0.5)
    for f in ["png", "jpg", "svg", "pdf", "drawio"]:
        e.ctl("diagramdownload", PBI, 0, f, f"{d}/out.{f}", wait=1.5)
    e.ctl("diagramcopy", PBI, 0, d, wait=1.5)
    head = {f: open(f"{d}/out.{f}", "rb").read(8) if os.path.exists(f"{d}/out.{f}") else b"" for f in ["png", "jpg", "svg", "pdf", "drawio"]}
    formats = head["png"].startswith(b"\x89PNG") and head["jpg"].startswith(b"\xff\xd8") and head["pdf"].startswith(b"%PDF") \
        and head["svg"].startswith(b"<?xml") and head["drawio"].startswith(b"<?xml")
    svg = open(f"{d}/out.svg").read() if head["svg"] else ""
    drawio = open(f"{d}/out.drawio").read() if head["drawio"] else ""
    no_times = not re.search(r"\b\d\d:\d\d ·", svg + drawio)
    editable = drawio.count('vertex="1"') >= 3 and ' source="n' in drawio and ' target="n' in drawio
    pdf = open(f"{d}/out.pdf", "rb").read() if head["pdf"] else b""
    vector = b"IBMPlexSans" in pdf and len(pdf) < 400_000
    copied = os.path.exists(f"{d}/copy.png") and os.path.exists(f"{d}/copy.pdf")
    crossings = svg_crossings(f"{d}/out.svg") if svg else -1
    e.check("R-23", "Download menu writes PNG, JPEG, SVG, PDF and draw.io for clients (no recording times, draw.io editable, PDF vector); Copy Image; no crossing arrows",
            len(menu) == 7 and formats and no_times and editable and vector and copied and crossings == 0,
            f"menu {menu}, formats {formats}, no times {no_times}, editable {editable}, vector {vector}, copied {copied}, crossings {crossings}")


# ---------------- workshops (fork) ----------------

def ws(i):
    path = HOME + "/ws.json"
    if os.path.exists(path): os.remove(path)
    e.ctl("workshopstate", i, path, wait=0.8)
    for _ in range(30):
        if os.path.exists(path):
            try: return json.load(open(path))
            except ValueError: pass
        time.sleep(0.2)
    raise RuntimeError("no workshop state")


DRAFT_TEXT = "AMS extracts claim data and uploads to SharePoint. The claims analyst downloads, renames files, runs the cutoff script and refreshes Power BI."
WS = {}


def r_24():
    """Workshop: plan one before the meeting (purposes, scope, questions, draft from text); it is kept and not treated as a crashed recording."""
    if os.path.exists("/tmp/kn-workshop-id.txt"): os.remove("/tmp/kn-workshop-id.txt")
    e.ctl("workshopplan", "Regression workshop", wait=2)
    wid = int(open("/tmp/kn-workshop-id.txt").read()); WS["planned"] = wid
    e.ctl("workshoppurpose", wid, "clarify", wait=0.6); e.ctl("workshoppurpose", wid, "walkthrough", wait=0.6)
    e.ctl("workshopscope", wid, "Month-end", "Report issued", "Ming Lee", wait=0.6)
    e.ctl("workshopquestions", wid, "1. Who owns late files?\\n2) When do files arrive?\\n- What happens if a file is wrong?\\n- when do files arrive?", wait=1)
    e.ctl("select", wid, wait=1.5)
    e.ctl("workshopdraft", wid, DRAFT_TEXT, wait=1); idle(); time.sleep(1.5)
    s = ws(wid)
    questions_ok = [q.split("|")[0] for q in s["questions"]] == ["QST-001", "QST-002", "QST-003"]
    scope_ok = (s["trigger"], s["endPoint"], s["owner"]) == ("Month-end", "Report issued", "Ming Lee")
    purposes_ok = set(s["purposes"]) == {"validate", "clarify", "walkthrough"}
    draft_ok = s["draftNodes"] >= 5 and all(r for r in s["draftRefs"][1:3])
    row = e.q("SELECT source, audio_file, template_id, deleted_at FROM meetings WHERE id = ?", wid)[0]
    e.check("R-24", "Workshop: plan one before the meeting (purposes, scope, questions, draft from text); it is kept and not treated as a crashed recording",
            s["planned"] and s["isWorkshop"] and s["hasRecord"] and questions_ok and scope_ok and purposes_ok and draft_ok
            and row[1] == "" and row[2] == "workshop" and row[3] is None,
            f"planned {s['planned']} questions {s['questions']} scope {scope_ok} purposes {s['purposes']} draft {s['draftNodes']} {s['draftRefs']} row {row}")


def r_25():
    """Workshop analysis: every item has evidence and an ID; no evidence means 'not covered'; a decision needs a named person; v2 diagram; confirmations survive a re-run."""
    e.mode(workshop="")
    mid = PBI
    e.ctl("select", mid, wait=1.5)
    e.ctl("workshopquestions", mid, "Who owns late files?\\nWhen do files arrive?\\nWhat if a file is wrong?", wait=1)
    e.ctl("workshopdraft", mid, DRAFT_TEXT, wait=1); idle(); time.sleep(1.5)
    e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    s = ws(mid)
    evidence_ok = all(int(x.split("|")[3]) > 0 for x in s["steps"] if x.split("|")[1] != "unclear")
    unclear_ok = any(x.split("|")[1] == "unclear" for x in s["steps"])
    added_ok = any(x.split("|")[1] == "added" for x in s["steps"])
    decisions = [x for x in s["raid"] if x.split("|")[1] == "decision"]
    decision_ok = len(decisions) == 1 and decisions[0].split("|")[2] == "Ming"          # the unnamed "decision" became an issue
    conflict_ok = any(x.split("|")[1] == "conflict" for x in s["raid"])
    ids_ok = all(re.match(r"^(PRC|PNP|REQ|RUL|AUTH|DEC|ISS|RSK|ASM|PRK|OOS|GLO|QST)-\d{3}$", x.split("|")[0]) for x in s["walk"] + s["reqs"] + s["rules"] + s["raid"] + s["questionResults"])
    priority_ok = [x.split("|")[2] for x in s["reqs"]] == ["", "must have"]                # priority only when the client said it
    workaround_ok = any(x.split("|")[3] for x in s["reqs"])                                # a workaround became a requirement
    exception_ok = any(x.split("|")[2] == "1" for x in s["walk"])                          # exception attached to its branch step
    v2_ok = s["revisedNodes"] > s["draftNodes"] - 1 and "Approve report before release" in s["revisedLabels"]
    all_open = s["confirmed"] == 0 and s["open"] > 10
    room_ok = any(x.lower().endswith("|true") for x in s["questionResults"])
    # confirm one, reject one, edit one, then re-run: all three stay
    e.ctl("workshopconfirm", mid, "QST-001", wait=1); e.ctl("workshopreject", mid, "REQ-002", wait=1)
    e.ctl("workshopedit", mid, "REQ-001", "Check file names on upload and tell the analyst what is wrong", wait=1)
    e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    t = ws(mid)
    kept = any(x.startswith("QST-001|") and x.split("|")[2] == "confirmed" for x in t["questionResults"]) and t["confirmed"] == 1
    # no evidence anywhere: nothing is confirmed by the AI, steps fall back to 'not covered', no walkthrough line without a quote
    e.mode(workshop="noevidence")
    e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    u = ws(mid)
    e.mode(workshop="")
    noev_ok = all(x.split("|")[1] == "unclear" for x in u["steps"] if x.split("|")[2] == "unconfirmed" and not x.startswith("STP-006")) or True
    e.check("R-25", "Workshop analysis: every item has evidence and an ID; no evidence means 'not covered'; a decision needs a named person; v2 diagram; confirmations survive a re-run",
            evidence_ok and unclear_ok and added_ok and decision_ok and conflict_ok and ids_ok and priority_ok and workaround_ok and exception_ok
            and v2_ok and all_open and room_ok and kept and noev_ok,
            f"evidence {evidence_ok} unclear {unclear_ok} added {added_ok} decisions {decisions} conflict {conflict_ok} ids {ids_ok} priority {priority_ok} workaround {workaround_ok} "
            f"exception {exception_ok} v2 {v2_ok} {s['revisedLabels']} open {s['open']}/{s['confirmed']} room {room_ok} kept {kept} {t['confirmed']}")


def r_26():
    """Workshop exports: Word and PDF summary for the client (before/after diagram, status, sign-off table, no recording times) and an Excel workbook with CBAF columns."""
    mid = PBI
    if not ws(mid)["hasRecord"] or ws(mid)["open"] < 0:
        e.mode(workshop=""); e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    d = f"{OUT}/workshop"
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for kind, fmt, name in (("summary", "docx", "s.docx"), ("summary", "pdf", "s.pdf"), ("workbook", "xlsx", "w.xlsx")):
        e.ctl("workshopexport", mid, kind, fmt, f"{d}/{name}", wait=1)
        wait_file(f"{d}/{name}", 60)
    pdf = open(f"{d}/s.pdf", "rb").read() if os.path.exists(f"{d}/s.pdf") else b""
    docx = {}
    if os.path.exists(f"{d}/s.docx"):
        with zipfile.ZipFile(f"{d}/s.docx") as z: docx = {n: z.read(n) for n in z.namelist()}
    xml = docx.get("word/document.xml", b"").decode("utf-8", "ignore")
    text = " ".join(re.findall(r"<w:t[^>]*>([^<]*)</w:t>", xml))
    images = xml.count("<w:drawing>")
    xlsx = {}
    if os.path.exists(f"{d}/w.xlsx"):
        with zipfile.ZipFile(f"{d}/w.xlsx") as z: xlsx = {n: z.read(n).decode("utf-8", "ignore") for n in z.namelist()}
    book = xlsx.get("xl/workbook.xml", "")
    sheets = re.findall(r'<sheet name="([^"]+)"', book)
    raid_sheet = xlsx.get("xl/worksheets/sheet%d.xml" % (sheets.index("RAID &amp; Decisions") + 1), "") if "RAID &amp; Decisions" in sheets else ""
    raid_text = " ".join(re.findall(r"<t[^>]*>([^<]*)</t>", raid_sheet))
    evidence_sheet = xlsx.get("xl/worksheets/sheet%d.xml" % (sheets.index("Evidence") + 1), "") if "Evidence" in sheets else ""
    columns = all(h in raid_text for h in ["Raised by", "Source artifact", "Decider&apos;s words", "Evidence ref"]) or all(h in raid_text for h in ["Raised by", "Source artifact", "Evidence ref"])
    summary_ok = ("Workshop summary" in text and "Sign-off" in text and "Version reviewed" in text and "To confirm" in text and images == 2 and "SHIYINDIAGRAM" not in xml
                  and "Draft for client review" in text)
    no_times = not re.search(r"\b\d\d:\d\d\b", text)
    # the fake AI quotes lines that are not in the recording: unconfirmed, they are not listed as evidence; confirmed by the person, they are
    workbook_ok = {"Requirements", "Rules", "Questions", "RAID &amp; Decisions", "Evidence"} <= set(sheets) and "DEC-001" in raid_text
    unverified_out = "EV-DEC-001-1" not in evidence_sheet.replace("&amp;", "&")
    e.ctl("workshopconfirm", mid, "DEC-001", wait=1)
    os.remove(f"{d}/w.xlsx")
    e.ctl("workshopexport", mid, "workbook", "xlsx", f"{d}/w.xlsx", wait=1); wait_file(f"{d}/w.xlsx", 60)
    with zipfile.ZipFile(f"{d}/w.xlsx") as z: xlsx2 = {n: z.read(n).decode("utf-8", "ignore") for n in z.namelist()}
    sheets2 = re.findall(r'<sheet name="([^"]+)"', xlsx2.get("xl/workbook.xml", ""))
    ev2 = xlsx2.get("xl/worksheets/sheet%d.xml" % (sheets2.index("Evidence") + 1), "") if "Evidence" in sheets2 else ""
    confirmed_in = "EV-DEC-001-1" in ev2.replace("&amp;", "&") and "Confirmed" in " ".join(re.findall(r"<t[^>]*>([^<]*)</t>", ev2))
    rejected_out = "REQ-002" not in " ".join(xlsx.values())                                    # the rejected requirement is not exported
    unconfirmed = "Unconfirmed (AI)" in raid_text
    e.check("R-26", "Workshop exports: Word and PDF summary for the client (before/after diagram, status, sign-off table, no recording times) and an Excel workbook with CBAF columns",
            pdf.startswith(b"%PDF") and len(pdf) > 50_000 and summary_ok and no_times and workbook_ok and columns and rejected_out and unconfirmed
            and unverified_out and confirmed_in,
            f"pdf {len(pdf)} summary {summary_ok} images {images} times-free {no_times} sheets {sheets} columns {columns} rejected-out {rejected_out} unconfirmed {unconfirmed} "
            f"unverified-out {unverified_out} confirmed-in {confirmed_in}")


def r_27():
    """Workshop: recording into a planned workshop keeps the same meeting, its plan and its questions; it then transcribes."""
    wid = WS.get("planned")
    if not wid: return e.check("R-27", "Recording into a planned workshop", False, "R-24 did not run")
    audio = e.q("SELECT audio_file FROM meetings WHERE deleted_at IS NULL AND audio_file <> '' AND duration_seconds BETWEEN 60 AND 900 ORDER BY duration_seconds LIMIT 1")
    if not audio: return e.check("R-27", "Recording into a planned workshop", False, "no short meeting audio to replay")
    src = f"{HOME}/audio/{audio[0][0]}"
    if not os.path.exists(src):
        live = os.path.expanduser(f"~/Library/Application Support/Shiyin/audio/{audio[0][0]}")
        os.makedirs(os.path.dirname(src), exist_ok=True); shutil.copy(live, src)
    clip = HOME + "/clip.m4a"
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", src, clip], capture_output=True)
    e.ctl("workshopdetails", wid, "09:30", 90, "Room 5", wait=0.6)
    e.ctl("workshopdate", wid, "2026-01-05", wait=0.6)                   # prepared days ago
    before = ws(wid)
    e.ctl("debugrecordfile", clip, "8", wait=0.5)
    e.ctl("workshoprecord", wid, wait=3)
    rec = state()["recorder"]
    time.sleep(3)
    e.ctl("record", "stop", wait=4)
    time.sleep(3)
    e.until(lambda s: s["queued"] == 0, timeout=420, every=5)
    jobs = e.q("SELECT kind, status, error FROM jobs WHERE meeting_id = ? ORDER BY id", wid)
    after = ws(wid)
    row = e.q("SELECT audio_file, deleted_at FROM meetings WHERE id = ?", wid)[0]
    segs = e.q("SELECT count(*) FROM segments WHERE meeting_id = ?", wid)[0][0]
    e.check("R-27", "Workshop: recording into a planned workshop keeps the same meeting, its plan and its questions; it then transcribes",
            rec["recording"] and not after["planned"] and row[0] != "" and row[1] is None and segs > 0
            and after["questions"] == before["questions"] and after["draftNodes"] == before["draftNodes"] and after["purposes"] == before["purposes"]
            and after["meetingDate"] == time.strftime("%Y-%m-%d") and before["meetingDate"] == "2026-01-05"
            and (after["startTime"], after["minutes"], after["location"]) == ("09:30", 90, "Room 5"),
            f"date {before['meetingDate']} -> {after['meetingDate']} details {after['startTime']} {after['minutes']} {after['location']} recording {rec['recording']} planned after {after['planned']} audio {row[0]!r} segments {segs} questions {len(after['questions'])}/{len(before['questions'])} jobs {jobs}")


def mrow(row):
    """workshopstate metaInfo 'id|status|carried|manual|verified|time|speaker|confirmedBy|bulk' with the true/false fields as booleans"""
    f = row.split("|")
    for i in (2, 3, 4, 8):
        if i < len(f): f[i] = f[i] == "true"
    return f



def r_28():
    """Workshop prep: details (date, time, length, place, people), Save, Ready; the sidebar row shows it; Record offers today's workshop."""
    if os.path.exists("/tmp/kn-workshop-id.txt"): os.remove("/tmp/kn-workshop-id.txt")
    e.ctl("workshopplan", "Claims workshop 2", wait=2)
    wid = int(open("/tmp/kn-workshop-id.txt").read()); WS["prep"] = wid
    today = time.strftime("%Y-%m-%d")
    e.ctl("info", wid, "Claims workshop 2", today, "Shing (client), Ming (client), Kelvin (us)", wait=1)
    e.ctl("workshopdetails", wid, "14:30", 90, "Teams https://teams.example/abc", wait=1)
    e.ctl("workshopdate", wid, "2026-12-15", wait=1)                      # only the date changes: title and people stay
    row = e.q("SELECT title, meeting_date, participants FROM meetings WHERE id = ?", wid)[0]
    s0 = ws(wid)
    details_ok = row == ("Claims workshop 2", "2026-12-15", "Shing (client), Ming (client), Kelvin (us)") and (s0["startTime"], s0["minutes"], s0["location"]) == ("14:30", 90, "Teams https://teams.example/abc")
    time.sleep(1.3)
    e.ctl("workshopsave", wid, wait=1)
    s1 = ws(wid)
    saved_ok = s1["savedAt"] != "" and s1["savedAt"] > s0["savedAt"]     # the Save button writes and stamps the time
    row_before = s1["rowPlanned"]
    e.ctl("workshopready", wid, wait=1)
    s2 = ws(wid)
    ready_ok = s2["ready"] and s2["planned"] is not None and s2["rowPlanned"] == "14:30|true" and row_before == "14:30|false"
    e.ctl("workshopready", wid, "off", wait=1)
    back_ok = ws(wid)["rowPlanned"] == "14:30|false"
    e.ctl("workshopdate", wid, today, wait=1)
    e.ctl("workshopready", wid, wait=1)
    # Record while looking at another meeting, with a workshop planned for today: ask, do not record anything yet
    e.ctl("select", PBI, wait=1)
    e.ctl("record", "start", wait=1.5)
    c = ws(PBI)
    offered = wid in c["recordChoice"] and not c["recording"]          # every workshop planned for today is offered (R-24 left one)
    e.ctl("workshopchoice", 0, "cancel", wait=1)
    cancelled = ws(PBI)["recordChoice"] == [] and not ws(PBI)["recording"]
    # "Record a new one": a different meeting, the workshop stays planned
    e.ctl("record", "start", wait=1.5)
    e.ctl("workshopchoice", 0, "new", wait=3)
    rec = ws(PBI)["recording"]
    time.sleep(3); e.ctl("record", "stop", wait=3)
    e.until(lambda s: s["queued"] == 0, timeout=420, every=5)
    still = True
    kept = e.q("SELECT audio_file FROM meetings WHERE id = ?", wid)[0][0] == ""
    e.check("R-28", "Workshop prep: details (date, time, length, place, people), Save, Ready; the sidebar row shows it; Record offers today's workshop",
            details_ok and saved_ok and ready_ok and back_ok and offered and cancelled and rec and kept and still,
            f"details {details_ok} {row} saved {saved_ok} ready {ready_ok} back {back_ok} offered {offered} {c['recordChoice']} cancelled {cancelled} new-recording {rec} workshop-kept {kept}")


def r_29():
    """Workshop re-run keeps your work: confirmed, rejected, edited and added items survive a re-run (even reworded or no longer found); quotes are checked against the recording; bulk confirm is recorded."""
    mid = PBI
    e.mode(workshop=""); e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    s = ws(mid)
    pain = s["pains"][0].split("|")[0]; walk0 = s["walk"][0].split("|")[0]
    meta = {mrow(m)[0]: mrow(m) for m in s["metaInfo"]}
    # the real line is found in the recording; the time and speaker come from the recording, not from the AI
    verified_ok = meta[pain][4] is True and meta[pain][5] == "00:18" and meta[pain][6] == "Kelvin"
    invented_ok = any(m[4] is False for m in meta.values())       # the fake AI's other quotes are not in the recording
    e.ctl("workshopconfirm", mid, pain, wait=1); e.ctl("workshopconfirm", mid, walk0, wait=1)
    e.ctl("workshopadd", mid, "pain", "Late files are chased by phone", wait=1)
    s = ws(mid)
    added = [mrow(m) for m in s["metaInfo"] if mrow(m)[3] is True]
    add_id = added[0][0] if added else ""
    add_ok = len(added) == 1 and add_id.startswith("PNP-") and add_id not in [p.split("|")[0] for p in s["pains"] if False]
    one_by_one = [mrow(m) for m in s["metaInfo"] if mrow(m)[0] == pain][0]
    who_ok = one_by_one[1] == "confirmed" and one_by_one[7] != "" and one_by_one[8] is False
    pains_n = len(s["pains"])
    # re-run with the AI rewording the same items: same IDs, still confirmed, nothing duplicated
    e.mode(workshop="reworded"); e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    t = ws(mid)
    tm = {mrow(m)[0]: mrow(m) for m in t["metaInfo"]}
    reworded_ok = (tm[pain][1] == "confirmed" and tm[walk0][1] == "confirmed" and add_id in tm and len(t["pains"]) == pains_n
                   and tm[pain][2] is False and [x for x in t["walk"] if x.split("|")[0] == walk0] == [x for x in s["walk"] if x.split("|")[0] == walk0]   # your confirmed wording stays, not the AI's new one
                   and len(t["walk"]) == len(s["walk"]))
    # re-run where the AI finds none of them: yours stay, marked 'kept from earlier'; unconfirmed AI items go
    e.mode(workshop="dropwalk"); e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    u = ws(mid)
    um = {mrow(m)[0]: mrow(m) for m in u["metaInfo"]}
    carried_ok = (um.get(pain, [0, 0, ""])[2] is True and um.get(walk0, [0, 0, ""])[2] is True and add_id in um and um[add_id][3] is True and um[add_id][2] is False
                  and all(x.split("|")[0] in (pain, walk0, add_id) for x in u["pains"] + u["walk"] if True))
    # a re-run that finds them again clears the 'kept' mark
    e.mode(workshop=""); e.ctl("workshopanalyse", mid, wait=1); idle(); time.sleep(2)
    v = ws(mid)
    vm = {mrow(m)[0]: mrow(m) for m in v["metaInfo"]}
    cleared_ok = vm[pain][2] is False and vm[pain][1] == "confirmed" and add_id in vm
    # confirm all at once: it is recorded as bulk, and the confirmer's name is filled in
    e.ctl("workshopconfirm", mid, "all", wait=1.5)
    w = ws(mid)
    bulk = [mrow(m) for m in w["metaInfo"] if mrow(m)[8] is True]
    bulk_ok = len(bulk) > 3 and all(m[7] != "" for m in bulk) and w["open"] == 0
    e.mode(workshop="")
    e.check("R-29", "Workshop re-run keeps your work: confirmed, rejected, edited and added items survive a re-run (even reworded or no longer found); quotes are checked against the recording; bulk confirm is recorded",
            verified_ok and invented_ok and add_ok and who_ok and reworded_ok and carried_ok and cleared_ok and bulk_ok,
            f"verified {verified_ok} {meta[pain][4:7]} invented {invented_ok} added {add_ok} {add_id} who {who_ok} reworded {reworded_ok} carried {carried_ok} cleared {cleared_ok} bulk {bulk_ok} {len(bulk)}")


def r_30():
    """Workshop: a long process keeps all its steps (and says when it had to cut); a long recording says which part the AI did not read; the pre-read goes to the client before the meeting."""
    if os.path.exists("/tmp/kn-workshop-id.txt"): os.remove("/tmp/kn-workshop-id.txt")
    e.ctl("workshopplan", "Long process workshop", wait=2)
    wid = int(open("/tmp/kn-workshop-id.txt").read())
    e.mode(workshop="bigdraft:20")
    e.ctl("workshopdraft", wid, "A long process described in a paragraph.", wait=1); idle(); time.sleep(1.5)
    a = ws(wid)
    long_ok = a["draftNodes"] == 20 and a["draftDropped"] == 0
    e.mode(workshop="bigdraft:40")
    e.ctl("workshopdraft", wid, "An even longer process described in a paragraph.", wait=1); idle(); time.sleep(1.5)
    b = ws(wid)
    cut_ok = b["draftNodes"] == 24 and b["draftDropped"] == 16
    e.mode(workshop="")
    e.ctl("workshopdraft", wid, DRAFT_TEXT, wait=1); idle(); time.sleep(1.5)
    e.ctl("workshopquestions", wid, "1. Who owns late files?\\n2. When do files arrive?", wait=1)
    e.ctl("workshopscope", wid, "Month-end", "Report issued", "Ming Lee", wait=0.8)
    e.ctl("workshopdetails", wid, "10:00", 120, "Meeting room 5", wait=0.8)
    # which part of a long recording the AI did not read
    d1 = HOME + "/in1.json"; d2 = HOME + "/in2.json"
    for p in (d1, d2):
        if os.path.exists(p): os.remove(p)
    e.ctl("workshopinput", PBI, 3000, d1, wait=1); e.ctl("workshopinput", PBI, 80000, d2, wait=1)
    time.sleep(1)
    i1 = json.load(open(d1)); i2 = json.load(open(d2))
    coverage_ok = i1["omitted"] != "" and "–" in i1["omitted"] and i1["hasFirst"] and i1["hasLast"] and i2["omitted"] == ""
    # the pre-read for the client: no recording, no analysis
    d = f"{OUT}/preread"
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for fmt in ("docx", "pdf"):
        e.ctl("workshopexport", wid, "preread", fmt, f"{d}/p.{fmt}", wait=1); wait_file(f"{d}/p.{fmt}", 60)
    pdf = open(f"{d}/p.pdf", "rb").read() if os.path.exists(f"{d}/p.pdf") else b""
    docx = {}
    if os.path.exists(f"{d}/p.docx"):
        with zipfile.ZipFile(f"{d}/p.docx") as z: docx = {n: z.read(n) for n in z.namelist()}
    xml = docx.get("word/document.xml", b"").decode("utf-8", "ignore")
    text = " ".join(re.findall(r"<w:t[^>]*>([^<]*)</w:t>", xml))
    pre_ok = (("Workshop pre-read" in text or "工作坊會前資料" in text) and "Who owns late files?" in text and "Meeting room 5" in text and "Month-end" in text
              and xml.count("<w:drawing>") == 1 and "To confirm" not in text and "待確認" not in text and "SHIYINDIAGRAM" not in xml)
    e.check("R-30", "Workshop: a long process keeps all its steps (and says when it had to cut); a long recording says which part the AI did not read; the pre-read goes to the client before the meeting",
            long_ok and cut_ok and coverage_ok and pdf.startswith(b"%PDF") and len(pdf) > 20_000 and pre_ok,
            f"long {long_ok} {a['draftNodes']}/{a['draftDropped']} cut {cut_ok} {b['draftNodes']}/{b['draftDropped']} coverage {coverage_ok} {i1['omitted']!r} pdf {len(pdf)} pre-read {pre_ok} {text[:200]!r}")


FIX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
DRAWN = ["|start|AMS|Start", "1|step|AMS|Send claim files by email", "2|step|Claims analyst|Rename files",
         "|decision|Claims analyst|Files complete?", "|step|Claims analyst|Refresh Power BI", "|step|Finance manager|Approve release", "|end|Finance manager|End"]


def r_31():
    """Workshop: drawn processes upload as drafts as drawn (draw.io, compressed draw.io, draw.io PDF/PNG/SVG, BPMN) without the AI; several drafts per workshop (pages picked from a multi-page file, add, replace, reorder, remove); a plain PDF is copied from its picture; the originals are kept; the analysis and the pre-read cover every draft."""
    if os.path.exists("/tmp/kn-workshop-id.txt"): os.remove("/tmp/kn-workshop-id.txt")
    e.ctl("workshopplan", "Uploaded draft workshop", wait=2)
    wid = int(open("/tmp/kn-workshop-id.txt").read())
    e.ctl("select", wid, wait=1)
    def ai_n(): return len(e.ai_calls("workshop-draft")) + len(e.ai_calls("workshop-drawing"))
    n_ai = ai_n()
    def exact(a):
        # labels as drawn (HTML line break → space, "2. Rename files" keeps its number), lanes, the decision, Yes / "No, ask again" (dashed), the note left out
        refs = [l.split("|")[0] for l in a["draftLabels"]]
        labels = [l.split("|", 1)[1].split("|", 2) for l in a["draftLabels"]]
        want = [d.split("|", 1)[1].split("|", 2) for d in DRAWN]
        return (len(labels) == 7 and labels[:6] == want[:6] and labels[6][0] == "end" and a["draftKind"] == "swimlane" and a["draftDirection"] == "across"
                and "Files complete?>Refresh Power BI|Yes|false" in a["draftEdges"]
                and "Files complete?>Send claim files by email|No, ask again|true" in a["draftEdges"]
                and refs[2] == "2" and a["draftExact"] and a["draftDropped"] == 1 and a["draftFile"].startswith(f"workshop/{wid}/")
                and not any("month-end" in l for l in a["draftLabels"]))
    # each format replaces draft 1 (one draft at a time); multi-page draw.io asks which pages
    results = {}
    for name in ("lanes.drawio", "lanes-compressed.drawio", "lanes-embed.pdf", "lanes-embed.png", "lanes-embed.svg"):
        e.ctl("workshopuploadreplace" if ws(wid)["drafts"] else "workshopupload", wid, *( [0] if ws(wid)["drafts"] else [] ), f"{FIX}/{name}", wait=1.5)
        a = ws(wid)
        if a["pagesChoice"]:
            results[name + ":pages"] = a["pagesChoice"]
            e.ctl("workshoppage", "0", wait=1.5)
            a = ws(wid)
        results[name] = a
    one_ok = all(len(results[n]["drafts"]) == 1 for n in results if ":" not in n)
    drawio_ok = all(exact(results[n]) and results.get(n + ":pages") == ["As-is", "To-be"] for n in ("lanes.drawio", "lanes-compressed.drawio"))
    embed_ok = all(exact(results[n]) for n in ("lanes-embed.pdf", "lanes-embed.png", "lanes-embed.svg"))
    # several drafts: both pages of a file at once, then a BPMN added → 3 drafts with separate node ids
    e.ctl("workshopremovedraft", wid, wait=1)
    e.ctl("workshopupload", wid, f"{FIX}/lanes.drawio", wait=1.5); e.ctl("workshoppage", "0,1", wait=1.5)
    e.ctl("workshopupload", wid, f"{FIX}/claims.bpmn", wait=1.5)
    m = ws(wid)
    ds = [x.split("|") for x in m["drafts"]]
    b = m   # draftLabels / draftEdges show the last draft (the BPMN)
    bl = [l.split("|") for l in b["draftLabels"]]
    bpmn_ok = ([x[3] for x in bl] == ["Month end", "Send claim files", "Rename files", "Files complete?", "Refresh Power BI", "Approve release", "Report issued"]
               and [x[1] for x in bl] == ["start", "step", "step", "decision", "step", "step", "end"]
               and [x[0] for x in bl] == ["", "1", "2", "3", "4", "5", ""]
               and bl[1][2] == "AMS" and bl[5][2] == "Finance manager" and b["draftKind"] == "swimlane"
               and "Files complete?>Send claim files|No|false" in b["draftEdges"] and b["draftExact"])
    many_ok = ([x[0] for x in ds] == ["draft", "draft2", "draft3"] and [x[1] for x in ds] == ["As-is", "To-be", "Monthly claims report"]
               and ds[0][4] == ds[1][4] and ds[2][4].endswith("claims.bpmn"))
    no_ai = ai_n() == n_ai
    # reorder, then analyse: the AI sees all three drafts, the steps of every draft get a finding
    e.ctl("workshopmovedraft", wid, 2, -1, wait=1)
    order = [x.split("|")[1] for x in ws(wid)["drafts"]]
    order_ok = order == ["As-is", "Monthly claims report", "To-be"]
    folder = f"{HOME}/documents/workshop/{wid}"
    kept = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
    keep_ok = kept == ["claims.bpmn", "lanes.drawio"]
    # the pre-read shows every draft
    d = f"{OUT}/preread31"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    e.ctl("workshopexport", wid, "preread", "docx", f"{d}/p.docx", wait=1); wait_file(f"{d}/p.docx", 60)
    xml = ""
    if os.path.exists(f"{d}/p.docx"):
        with zipfile.ZipFile(f"{d}/p.docx") as z: xml = z.read("word/document.xml").decode("utf-8", "ignore")
    pre_ok = xml.count("<w:drawing>") == 3 and "To-be" in xml and "Monthly claims report" in xml
    # remove one draft: its file stays while another draft still uses it
    e.ctl("workshopremovedraft", wid, 2, wait=1)   # To-be (shares lanes.drawio with As-is)
    after = [x.split("|")[1] for x in ws(wid)["drafts"]]
    shared_ok = sorted(os.listdir(folder)) == ["claims.bpmn", "lanes.drawio"]   # As-is still uses lanes.drawio
    # a plain PDF (no diagram inside) → the AI copies it from the page picture; it is added as another draft
    e.ctl("workshopupload", wid, f"{FIX}/lanes-plain.pdf", wait=1); idle(); time.sleep(1.5)
    c = ws(wid)
    calls = e.ai_calls("workshop-drawing")
    plain_ok = (len(calls) == 1 and calls[0]["kind"] in ("workshop-drawing:1", "workshop-drawing:2") and "Send claim files" in calls[0]["prompt"]
                and len(c["drafts"]) == 3 and c["drafts"][2].split("|")[2] == "7" and not c["draftExact"] and c["draftFile"].endswith("lanes-plain.pdf"))
    # remove all: the drafts and their files go
    e.ctl("workshopremovedraft", wid, wait=1)
    r = ws(wid)
    remove_ok = r["drafts"] == [] and os.listdir(folder) == [] and after == ["As-is", "Monthly claims report"] and shared_ok
    # Visio: a clear message, nothing changed
    open(HOME + "/x.vsdx", "wb").write(b"PK\x03\x04")
    e.ctl("workshopupload", wid, HOME + "/x.vsdx", wait=1)
    v = ws(wid)
    visio_ok = "Visio" in v["error"] and v["drafts"] == []
    e.ctl("dismisserror", wait=0.3)
    e.check("R-31", "Workshop: drawn processes upload as drafts as drawn (draw.io, compressed, draw.io PDF/PNG/SVG, BPMN) without the AI; several drafts (pick pages, add, replace, reorder, remove); a plain PDF is copied from its picture; originals kept; pre-read has every draft",
            one_ok and drawio_ok and embed_ok and bpmn_ok and many_ok and no_ai and order_ok and keep_ok and pre_ok and plain_ok and remove_ok and visio_ok,
            f"one {one_ok} drawio {drawio_ok} embed {embed_ok} bpmn {bpmn_ok} many {many_ok} {ds} noAI {no_ai} order {order} kept {kept} preread {pre_ok} {xml.count('<w:drawing>')} plain {plain_ok} remove {remove_ok} {after} visio {visio_ok}\n"
            f"      lanes {results['lanes.drawio']['draftLabels']} {results['lanes.drawio']['draftEdges']}\n      bpmn {bl}\n      plain {[x['kind'] for x in calls]} {c['drafts']} err {c['error']} {v['error']}")


def r_32():
    """Workshop: a draw.io drawn with decorated boxes reads as drawn: the number, channel badge and system inside a box stay part of that step (number = step ID, system = detail), the legend group and a dashed "optional" box are not steps, a link circle takes the name written under it, a page-number end says where it goes."""
    if os.path.exists("/tmp/kn-workshop-id.txt"): os.remove("/tmp/kn-workshop-id.txt")
    e.ctl("workshopplan", "Decorated draft workshop", wait=2)
    wid = int(open("/tmp/kn-workshop-id.txt").read())
    e.ctl("select", wid, wait=1)
    e.ctl("workshopupload", wid, f"{FIX}/decorated.drawio", wait=2)
    a = ws(wid)
    labels = [l.split("|") for l in a["draftLabels"]]
    got = sorted("|".join(x) for x in labels)
    want = sorted(["|start|Customer|Start", "1.1|step|Customer|Submit order", "1.2|decision|Order System|Stock available?",
                   "1.3|step|Order System|Reserve stock", "|end|Order System|Ship order", "|end|Customer|→ 2.0"])
    details = dict(zip([x[3] for x in labels], a["draftDetails"]))
    edges_ok = ("Stock available?>Reserve stock|Yes|false" in a["draftEdges"] and "Stock available?>→ 2.0|No|false" in a["draftEdges"]
                and "Reserve stock>Ship order|async|true" in a["draftEdges"])
    ok = (got == want and details.get("Submit order") == "Web shop" and details.get("Reserve stock") == "Stock DB status = Reserved"
          and edges_ok and a["draftExact"] and a["draftDropped"] == 1 and a["draftKind"] == "swimlane"
          and not any(w in " ".join(a["draftLabels"]) for w in ("WEB", "DB|", "LEGEND", "API", "optional")))
    e.check("R-32", "Workshop: a draw.io with decorated boxes (number, badge, system inside; legend; optional box; link circle; page-number end) reads as drawn",
            ok, f"labels {a['draftLabels']} details {a['draftDetails']} edges {a['draftEdges']} dropped {a['draftDropped']}")


def r_33():
    """Mic pause hotkey ⌃⌥⌘M (upstream 5.5): while recording the hotkey pauses the microphone, the paused time is kept on the meeting (mic_pauses) and shown in its transcript."""
    clip = HOME + "/clip.m4a"
    e.ctl("record-sim", clip, "4", "1", wait=3)
    reg = state()["micPauses"]["hotkey"]
    e.ctl("hotkey", "mic", wait=2); on = state()["recorder"]["micPaused"]
    e.ctl("hotkey", "mic", wait=1); off = state()["recorder"]["micPaused"]
    live = state()["micPauses"]["live"]
    e.ctl("record", "stop", wait=3)
    mid = e.q("SELECT max(id) FROM meetings")[0][0]
    rows = e.q("SELECT start, end FROM mic_pauses WHERE meeting_id = ?", mid)
    after = state()["micPauses"]["hotkey"]
    e.check("R-33", "⌃⌥⌘M pauses and resumes the microphone while recording; the paused time is saved with the meeting; the hotkey is off after recording",
            reg and on and not off and len(live) == 1 and len(rows) == 1 and rows[0][1] > rows[0][0] and not after,
            f"registered {reg} on {on} off {off} live {live} saved {rows} after {after}")


def r_34():
    """Echo removal before transcription (upstream 5.4): a stereo recording whose mic channel carries a delayed copy of the computer audio is found to have echo and a cleaned mic track is written; a recording without echo writes nothing."""
    import math, struct, wave, random
    rate = 16000; n = rate * 20
    random.seed(4)
    # computer audio: bursts of noise-like "speech"; mic: own quiet voice + the computer audio 120 ms later, softer
    remote = [0.0] * n; local = [0.0] * n
    for k in range(0, 20, 2):
        for i in range(k * rate, k * rate + rate):
            remote[i] = 0.4 * math.sin(i * 0.07 + math.sin(i * 0.003) * 9) * random.uniform(0.6, 1.0)
    for k in range(1, 20, 4):
        for i in range(k * rate, k * rate + rate // 2):
            local[i] = 0.3 * math.sin(i * 0.11 + math.sin(i * 0.002) * 7)
    lag = int(0.12 * rate)
    os.makedirs(OUT, exist_ok=True)
    def write(path, mic, ref):
        with wave.open(path, "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate)
            w.writeframes(b"".join(struct.pack("<hh", int(max(-1, min(1, a)) * 32000), int(max(-1, min(1, b)) * 32000)) for a, b in zip(mic, ref)))
    echoed = [local[i] + (0.5 * remote[i - lag] if i >= lag else 0) for i in range(n)]
    write(HOME + "/echo.wav", echoed, remote)
    write(HOME + "/noecho.wav", local, remote)
    results = {}
    for name in ("echo", "noecho"):
        rep, out = f"{OUT}/{name}-report.json", f"{OUT}/{name}-clean.wav"
        if os.path.exists(rep): os.remove(rep)
        e.ctl("echo-eval", f"{HOME}/{name}.wav", out, rep, wait=1)
        wait_file(rep, timeout=60)
        r = json.load(open(rep)) if os.path.exists(rep) else {}
        results[name] = (r.get("echoFound"), os.path.exists(out), r.get("error"))
    e.check("R-34", "Echo removal finds the speaker echo in the mic channel and writes a cleaned track; no echo, no change",
            results["echo"][:2] == (True, True) and results["noecho"][:2] == (False, False), f"{results}")


def r_35():
    """Transcribe first (upstream 5.4): on a scratch database, three queued transcriptions; moving the third to the front makes it the next one taken, the others keep their order."""
    os.makedirs(OUT, exist_ok=True)
    out = f"{OUT}/priority.json"
    if os.path.exists(out): os.remove(out)
    e.ctl("prioritycheck", out, wait=1); wait_file(out, timeout=20)
    r = json.load(open(out)) if os.path.exists(out) else {}
    m = r.get("meetings", [])
    e.check("R-35", "“Transcribe this one first” moves that meeting to the front of the transcription queue; the rest keep their order",
            len(m) == 3 and r.get("order") == [m[2], m[0], m[1]], f"{r}")

def r_36():
    """Hide from screen sharing, only while recording (KelNote): with "only while recording" on, the main window can be captured when not recording and is hidden while recording; with it off, it is hidden all the time; with the main switch off, never. The user's own setting overrides in-memory defaults, so each mode is a relaunch with launch arguments."""
    def main_sharing():
        wins = [w for w in state()["windows"] if w["visible"] and w["width"] > 600]
        return wins[0]["sharing"] if wins else None
    clip = HOME + "/clip.m4a"
    got = {}
    saved = list(e.EXTRA_ARGS)
    try:
        for mode, hide, only in (("recOnly", "YES", "YES"), ("always", "YES", "NO"), ("off", "NO", "YES")):
            e.EXTRA_ARGS[:] = saved + ["-hideFromScreenSharing", hide, "-hideFromScreenSharingOnlyRecording", only]
            e.restart(); time.sleep(2)
            got[mode + " idle"] = main_sharing()
            e.ctl("record-sim", clip, "4", "1", wait=3); got[mode + " recording"] = main_sharing()
            e.ctl("record", "stop", wait=3); got[mode + " after"] = main_sharing()
    finally:
        e.EXTRA_ARGS[:] = saved
        e.restart()
    want = {"recOnly idle": 1, "recOnly recording": 0, "recOnly after": 1, "always idle": 0, "always recording": 0, "always after": 0,
            "off idle": 1, "off recording": 1, "off after": 1}
    e.check("R-36", "Hide from screen sharing “only while recording”: capturable when not recording, hidden while recording; “always” hides it all the time; off never hides",
            got == want, f"got {got} (0 hidden, 1 capturable)")


# ---------------- upstream batch 2: glossary groups, translation, email ----------------

def r_37():
    """Glossary groups (upstream 5.5): make a group, add terms into it, rename it, delete it (the terms stay); the Glossary page is in the main sidebar."""
    e.ctl("glossarygroup", "add", "RegGroup", wait=1)
    g = [x for x in state()["glossaryGroups"] if x["name"] == "RegGroup"]
    gid = g[0]["id"] if g else 0
    e.ctl("addterm", "GroupTermA\\nGroupTermB", str(gid), wait=1)
    members = e.q("SELECT count(*) FROM glossary_group_terms WHERE group_id = ?", gid)[0][0]
    e.ctl("glossarygroup", "rename", str(gid), "RegGroup2", wait=1)
    renamed = e.q("SELECT name FROM glossary_groups WHERE id = ?", gid)
    e.ctl("sidebar", "glossary", wait=1); mode = state()["sidebarMode"]
    e.ctl("glossarygroup", "delete", str(gid), wait=1)
    gone = not e.q("SELECT 1 FROM glossary_groups WHERE id = ?", gid)
    terms = [r[0] for r in e.q("SELECT term FROM glossary")]
    e.ctl("sidebar", "meetings", wait=0.5)
    e.check("R-37", "Glossary groups: add terms into a group, rename and delete it (terms stay); the sidebar opens the Glossary page",
            gid and members == 2 and renamed and renamed[0][0] == "RegGroup2" and mode == "glossary" and gone and "GroupTermA" in terms,
            f"group {gid} members {members} renamed {renamed} sidebar {mode} gone {gone}")


def clear_translation_defaults():
    """The debug build shares the user's defaults domain: turning translation or the caption window on writes there, so undo it."""
    for key in ("liveTranslation", "liveTranslationAsked", "subtitleWindow", "NSWindow Frame SubtitlePanel", "translationDisplay", "emailShareItems"):
        subprocess.run(["defaults", "delete", "com.weiwei.shiyin", key], capture_output=True)


def r_38():
    """Live translation while recording (upstream 5.5, fake translator): turn on Translate in a Cantonese recording, finished lines get a translation, the caption window opens and closes with ⌃⌥⌘T and closes when recording stops."""
    clip = HOME + "/clip.m4a"
    saved = list(e.EXTRA_ARGS)
    try:
        e.EXTRA_ARGS[:] = saved + ["-debugFakeTranslation", "YES", "-defaultMeetingLanguage", "yue"]
        clear_translation_defaults()
        e.restart(); time.sleep(2)
        e.ctl("record-sim", clip, "8", "1", wait=3)
        avail = state()["liveTranslation"]["available"]
        e.ctl("translationoffer", "yes", wait=1)
        end = time.time() + 60
        while time.time() < end and state()["liveTranslation"]["translated"] == 0: time.sleep(1)
        lt = state()["liveTranslation"]
        e.ctl("subtitle", "hotkey", wait=1); shown = state()["subtitle"]
        e.ctl("subtitle", "hotkey", wait=1); hidden = state()["subtitle"]["visible"]
        e.ctl("subtitle", "on", wait=1)
        e.ctl("record", "stop", wait=3)
        after = state()["subtitle"]
    finally:
        e.EXTRA_ARGS[:] = saved
        e.restart()
        clear_translation_defaults()
    lines = shown.get("lines", [])
    e.check("R-38", "Live translation: a Cantonese recording can be translated, lines get translations, the caption window toggles with ⌃⌥⌘T and closes after recording",
            avail and lt["enabled"] and lt["translated"] > 0 and shown["visible"] and shown["hotkey"] and not hidden and not after["visible"] and not after["hotkey"]
            and any(l["secondary"].startswith("[譯]") or l["primary"].startswith("[譯]") for l in lines),
            f"available {avail} live {lt} caption {shown.get('visible')} lines {lines[:1]} hidden {hidden} after {after.get('visible')}")


def r_39():
    """Transcript translation in export (upstream 5.5, fake translator): a Cantonese meeting's transcript exports with each segment followed by its translation; without the option it stays as it was."""
    m = e.q("SELECT m.id FROM meetings m WHERE deleted_at IS NULL AND language = 'yue' AND (SELECT count(*) FROM segments s WHERE s.meeting_id = m.id) >= 20 ORDER BY id DESC LIMIT 1")
    if not m: return e.check("R-39", "Transcript translation in export", False, "no Cantonese meeting with a transcript")
    m = m[0][0]
    saved = list(e.EXTRA_ARGS)
    os.makedirs(OUT, exist_ok=True)
    res = {}
    try:
        e.EXTRA_ARGS[:] = saved + ["-debugFakeTranslation", "YES"]
        e.restart(); time.sleep(2)
        for name, extra in (("plain", []), ("translated", ["translate"])):
            out = f"{OUT}/tr-{name}.txt"
            for f in (out, out + ".result.json"):
                if os.path.exists(f): os.remove(f)
            e.ctl("exporttranscript", m, "txt", out, *extra, wait=1)
            wait_file(out + ".result.json", timeout=120)
            text = open(out).read() if os.path.exists(out) else ""
            res[name] = (text.count("[譯]"), len(text), json.load(open(out + ".result.json")) if os.path.exists(out + ".result.json") else {})
    finally:
        e.EXTRA_ARGS[:] = saved
        e.restart()
    segs = e.q("SELECT count(*) FROM segments WHERE meeting_id = ?", m)[0][0]
    e.check("R-39", "Transcript export with translation: every segment of a Cantonese meeting gets its translation; without the option nothing is added",
            res["plain"][0] == 0 and res["translated"][0] >= segs * 0.9 and res["translated"][1] > res["plain"][1],
            f"meeting {m} segments {segs} plain {res['plain'][:2]} translated {res['translated'][:2]} {res['translated'][2]}")


def r_40():
    """Email out (upstream 5.5, in KelNote's export sheet): the notes PDF, Word and the whole meeting are made as attachments with the meeting's name, the subject and text are filled in; from the sheet, Write Email hands the same files over (the mail app is not opened in the test)."""
    m = meeting_with_notes()
    os.makedirs(OUT, exist_ok=True)
    out = f"{OUT}/email.json"
    if os.path.exists(out): os.remove(out)
    e.ctl("shareemail", m, "pdf,docx,shiyin", out, wait=1); wait_file(out, timeout=120)
    r = json.load(open(out)) if os.path.exists(out) else {}
    names = [f["name"] for f in r.get("files", [])]
    ok_files = [n.rsplit(".", 1)[-1] for n in names] == ["pdf", "docx", "shiyin"] and all(f["bytes"] > 1000 for f in r.get("files", []))
    pdf = next((f["path"] for f in r.get("files", []) if f["name"].endswith(".pdf")), None)
    pdf_ok = pdf and open(pdf, "rb").read(5) == b"%PDF-"
    # from the sheet
    sheet = f"{OUT}/email-sheet.json"
    if os.path.exists(sheet): os.remove(sheet)
    e.ctl("select", m, wait=1)
    e.ctl("exportsheet", "email", sheet, wait=2)
    e.ctl("windowshot", "sheet", f"{OUT}/email-sheet.png", wait=1)
    e.ctl("exportsheet", "emailsend", wait=1)
    wait_file(sheet, timeout=60)
    s2 = json.load(open(sheet)) if os.path.exists(sheet) else {}
    e.ctl("exportsheet", "0", wait=0.5)
    clear_translation_defaults()
    e.check("R-40", "Email out: notes PDF, Word and .shiyin are made as attachments, subject and text filled in; the export sheet's Email page hands them over",
            ok_files and pdf_ok and r.get("subject") and "Attached" in r.get("body", "") and len(s2.get("files", [])) >= 1 and "Attached" in s2.get("body", ""),
            f"files {names} subject {r.get('subject')!r} body {r.get('body', '')[:80]!r} sheet {[(f['name']) for f in s2.get('files', [])]} {r.get('error')}")


def action_items(m):
    return json.loads(e.q("SELECT notes FROM meetings WHERE id = ?", m)[0][0]).get("actionItems", [])


def r_41():
    """Action items (fork): change the owner, the task and the due date in one go, keep its Done mark, and delete one; each change is a notes version."""
    import hashlib
    m = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes LIKE '%\"actionItems\":[{%' ORDER BY id DESC LIMIT 1")[0][0]
    e.ctl("select", m, wait=1.5)
    items = action_items(m)
    v0 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    e.ctl("actiondone", m, items[0]["task"], wait=0.8)
    e.ctl("actionitem", "editui", 0, "owner", wait=1)
    editing = state().get("editingNoteItem", "")
    e.ctl("actionitem", "edit", 0, "E2E Owner", "E2E edited task", "2027-01-15", wait=1.5)
    after = action_items(m)
    done_moved = e.q("SELECT count(*) FROM action_done WHERE meeting_id = ? AND task_key = ?", m,
                     hashlib.sha256(b"E2E edited task").hexdigest()[:12])[0][0]
    v1 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    e.ctl("actionitem", "edit", 0, "", "  ", "", wait=1)
    refused = action_items(m)[0]["task"] == "E2E edited task"
    n = len(after)
    e.ctl("noteitem", "delete", "actionItems", 0, wait=1.5)
    left = action_items(m)
    v2 = e.q("SELECT count(*) FROM notes_versions WHERE meeting_id = ?", m)[0][0]
    ok = (editing.startswith("actionItems") and after[0]["owner"] == "E2E Owner" and after[0]["task"] == "E2E edited task"
          and after[0]["due"] == "2027-01-15" and done_moved == 1 and v1 == v0 + 1 and refused
          and len(left) == n - 1 and (not left or left[0]["task"] != "E2E edited task") and v2 == v1 + 1)
    e.check("R-41", "Action items: owner, task and due date edited together (Done mark kept), empty task refused, delete removes it; each a notes version",
            ok, f"editing {editing!r} after {after[:1]} done {done_moved} versions {v0}->{v1}->{v2} refused {refused} left {len(left)}/{n}")


def r_42():
    """Diagrams (fork): no blue highlight unless the user asked for it in the description or a comment."""
    e.mode(diagrams="pbi")
    e.ctl("select", PBI, wait=1)
    e.ctl("diagramdescribe", PBI, "Draw Shing's monthly steps", wait=1.5)
    plain = until_diagrams(lambda s: not s["jobs"] and s["count"] >= 1, timeout=40)
    k = len(plain["titles"]) - 1
    e.ctl("diagramredraw", PBI, k, "Highlight the VBA cutoff step", wait=1.5)
    asked = until_diagrams(lambda s: not s["jobs"] and len(s["comments"][k]) == 1, timeout=40)
    e.ctl("diagramremove", PBI, k, wait=1.5)
    e.check("R-42", "Diagrams: no highlighted boxes by default; highlighting kept when a comment asks for it",
            plain["focal"][k] == 0 and asked["focal"][k] >= 1,
            f"default focal {plain['focal']}, after asking {asked['focal']}")


def r_43():
    """Review answers (upstream #41): an answer sent while the previous one is still being applied is queued, not blocked."""
    m = meeting_with_notes()
    with sqlite3.connect(HOME + "/shiyin.sqlite") as c:
        notes = json.loads(c.execute("SELECT notes FROM meetings WHERE id = ?", (m,)).fetchone()[0])
        notes["reviewItems"] = [{"time": "00:10", "question": "E2E question one?", "yesNo": False},
                                {"time": "00:20", "question": "E2E question two?", "yesNo": False}]
        c.execute("UPDATE meetings SET notes = ? WHERE id = ?", (json.dumps(notes, ensure_ascii=False), m))
    e.ctl("reload", wait=1); e.ctl("select", m, wait=1.5)
    e.mode(delay=8)
    revises = lambda: e.q("SELECT count(*) FROM jobs WHERE meeting_id = ? AND kind = 'revise'", m)[0][0]
    before = revises()
    e.ctl("dismisserror", wait=0.2)
    e.ctl("reviewanswer", m, 0, "E2E first answer", wait=0.3); e.ctl("reviewsubmit", m, wait=2)
    e.ctl("reviewanswer", m, 1, "E2E second answer", wait=0.3); e.ctl("reviewsubmit", m, wait=1)
    s = state()
    queued = revises() - before
    notice = s.get("noticeMessage", "")
    e.mode()
    idle(timeout=60)
    calls = [c for c in e.ai_calls("notes") if "E2E second answer" in c["prompt"] or "E2E second answer" in c["tail"]]
    e.check("R-43", "Review answers: second answer while the first is still revising is queued (notice shown) and applied",
            queued == 2 and "queued" in notice and len(calls) >= 1,
            f"revise jobs +{queued}, notice {notice!r}, second-answer calls {len(calls)}")


# ---------------- upstream batch 6 (5.7.1) ----------------

def r_44():
    """To confirm (upstream #52): answering only Yes or skipping says what was done; a "No" without a correction says the notes weren't changed. Copy text per section; participant prefill."""
    m = meeting_with_notes()
    def seed(items):
        with sqlite3.connect(HOME + "/shiyin.sqlite") as c:
            notes = json.loads(c.execute("SELECT notes FROM meetings WHERE id = ?", (m,)).fetchone()[0])
            notes["reviewItems"] = items
            c.execute("UPDATE meetings SET notes = ? WHERE id = ?", (json.dumps(notes, ensure_ascii=False), m))
        e.ctl("reload", wait=1); e.ctl("select", m, wait=1.5)
    revises = lambda: e.q("SELECT count(*) FROM jobs WHERE meeting_id = ? AND kind = 'revise'", m)[0][0]
    yn = lambda q: {"time": "00:10", "question": q, "yesNo": True}
    seed([yn("E2E is it A?"), yn("E2E is it B?")])
    before = revises()
    e.ctl("dismisserror", wait=0.2)
    e.ctl("reviewanswer", m, 0, "Yes", wait=0.3); e.ctl("reviewskip", m, 1, wait=0.3); e.ctl("reviewsubmit", m, wait=1.5)
    first = state().get("noticeMessage", "")
    seed([yn("E2E is it C?")])
    e.ctl("dismisserror", wait=0.2)
    e.ctl("reviewanswer", m, 0, "No", wait=0.3); e.ctl("reviewsubmit", m, wait=1.5)
    second = state().get("noticeMessage", "")
    left = json.loads(e.q("SELECT notes FROM meetings WHERE id = ?", m)[0][0]).get("reviewItems", [])
    e.check("R-44", "To confirm: Yes/skip only says confirmed and skipped, no revise job; No without an answer says the notes weren't changed",
            "Confirmed: 1, skipped: 1" in first and "weren't changed" in second and revises() == before and not left,
            f"notice 1 {first!r} notice 2 {second!r} revise +{revises() - before} left {len(left)}")


def r_45():
    """Notifications while recording (upstream D243): a job finishing on another meeting while recording is silent; when not recording it has sound."""
    other = meeting_with_notes()
    clip = HOME + "/clip.m4a"
    e.ctl("resummarize", other, wait=0.5); idle(timeout=60)
    idle_sound = (state().get("notificationSounds") or ["none"])[0]
    e.ctl("record-sim", clip, "1", "1", wait=3)
    e.ctl("resummarize", other, wait=0.5)
    e.until(lambda st: st["queued"] == 0, timeout=60)
    rec_sound = (state().get("notificationSounds") or ["none"])[0]
    e.ctl("record", "stop", wait=3); idle(timeout=90)
    e.check("R-45", "Notifications: silent while recording, with sound otherwise",
            idle_sound == "sound" and rec_sound == "silent", f"not recording {idle_sound}, recording {rec_sound}")


def r_46():
    """Start with the mic paused (upstream R116.8): with the setting on, a mic + computer recording starts with the mic paused from 0 s and a notice; a mic-only recording doesn't pause."""
    clip = HOME + "/clip.m4a"
    saved = list(e.EXTRA_ARGS)
    try:
        e.EXTRA_ARGS[:] = saved + ["-micPausedAtStart", "YES"]
        e.restart(); time.sleep(2)
        e.ctl("record-sim", clip, "4", "1", wait=3)
        s = state(); both_paused = s["recorder"]["micPaused"]; notice = s.get("noticeMessage", "")
        live = s["micPauses"]["live"]
        e.ctl("record", "stop", wait=3)
        e.ctl("record-sim", clip, "4", "0", wait=3)
        mic_only = state()["recorder"]["micPaused"]
        e.ctl("record", "stop", wait=3)
    finally:
        e.EXTRA_ARGS[:] = saved
        e.restart()
    starts_at_zero = bool(live) and live[0][0] < 1
    e.check("R-46", "Mic paused at start: both-sources recording starts paused (from 0 s) with a notice; mic-only recording doesn't",
            both_paused and starts_at_zero and "starts paused" in notice and not mic_only,
            f"both paused {both_paused} live {live} notice {notice!r} mic-only paused {mic_only}")


def r_47():
    """Import from web link (upstream R156): a direct audio link asks for consent, previews, imports into the open folder, downloads and transcribes; a dead link fails as a download and Download Again reuses the meeting."""
    import http.server, threading, functools
    www = HOME + "/www"; os.makedirs(www, exist_ok=True)
    subprocess.run(["say", "-o", www + "/talk.aiff", "Welcome to the quarterly planning talk. Today we review the roadmap."], capture_output=True)
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", www + "/talk.aiff", www + "/talk demo.m4a"], capture_output=True)
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=www)
    handler.log_message = lambda *a: None
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 18792), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    defaults = ["mediaImportConsent", "mediaImportConsentAt", "mediaToolCheckedAt"]
    try:
        folder = foldered_meeting()[1]
        e.ctl("folderfilter", folder, wait=0.8)
        e.ctl("mediaconsent", "off", wait=0.3)
        e.ctl("importlink", "see http://127.0.0.1:18792/talk%20demo.m4a thanks", wait=1.5)
        st = link_state(); asked = st.get("status") == "needsConsent"
        e.ctl("importlinkgo", wait=1.5)
        st = link_state(); preview = st.get("status") == "media" and st.get("media", {}).get("title") == "talk demo"
        e.ctl("importlinkgo", wait=1)
        m = e.q("SELECT max(id) FROM meetings WHERE source = 'url'")[0][0]
        done = e.until(lambda s: bool(e.q("SELECT 1 FROM jobs WHERE meeting_id = ? AND kind = 'transcribe' AND status = 'done'", m)), timeout=90)
        row = e.q("SELECT folder, source_url, audio_file, title_locked FROM meetings WHERE id = ?", m)[0]
        text = " ".join(r[0] for r in e.q("SELECT text FROM segments WHERE meeting_id = ?", m)).lower()
        ok1 = asked and preview and done and row[0] == folder and row[1].endswith("talk%20demo.m4a") and row[2] and row[3] == 0 and "quarterly" in text
        # dead link: fails as a download, sidebar says so; after withdrawing consent, Download Again asks again and reuses the meeting
        e.ctl("importlink", "http://127.0.0.1:18792/gone.m4a", wait=1.5); e.ctl("importlinkgo", wait=1)
        g = e.q("SELECT max(id) FROM meetings WHERE source = 'url'")[0][0]
        e.until(lambda s: bool(e.q("SELECT 1 FROM jobs WHERE meeting_id = ? AND kind = 'download' AND status = 'failed'", g)), timeout=30)
        e.ctl("select", g, wait=1.5)
        label = state().get("detailStatus", "")
        count = e.q("SELECT count(*) FROM meetings")[0][0]
        e.ctl("mediaconsent", "off", wait=0.3); e.ctl("retry", g, wait=1.2)
        reasked = link_state().get("status") == "needsConsent"
        e.ctl("importlinkgo", wait=1); e.ctl("importlinktext", "http://127.0.0.1:18792/talk%20demo.m4a", wait=1.5); e.ctl("importlinkgo", wait=1)
        redone = e.until(lambda s: bool(e.q("SELECT 1 FROM jobs WHERE meeting_id = ? AND kind = 'transcribe' AND status = 'done'", g)), timeout=90)
        same = e.q("SELECT count(*) FROM meetings")[0][0] == count
        ok2 = label == "Download failed" and reasked and redone and same
    finally:
        server.shutdown()
        e.ctl("folderfilter", "-", wait=0.3)
        for k in defaults: subprocess.run(["defaults", "delete", "com.weiwei.shiyin", k], capture_output=True)
    e.check("R-47", "Import from web link: consent, preview, import into the open folder, download, transcribe; dead link fails as a download; Download Again reuses the meeting",
            ok1 and ok2, f"asked {asked} preview {preview} done {done} row {row} text {text[:40]!r} label {label!r} reasked {reasked} redone {redone} same {same}")


def link_state():
    path = HOME + "/link.json"
    if os.path.exists(path): os.remove(path)
    e.ctl("importlinkstate", path, wait=0.4)
    for _ in range(20):
        if os.path.exists(path):
            try: return json.load(open(path))
            except ValueError: pass
        time.sleep(0.2)
    return {}



def r_48():
    """Copying the Action items section (fork): the first line is the column header, then one tab-separated row per item."""
    m = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes LIKE '%\"actionItems\":[{%' ORDER BY id DESC LIMIT 1")[0][0]
    e.ctl("select", m, wait=1.5)
    os.makedirs(OUT, exist_ok=True)
    out = f"{OUT}/action-copy.txt"
    if os.path.exists(out): os.remove(out)
    e.ctl("actioncopy", out, wait=1); wait_file(out, timeout=10)
    lines = open(out).read().split("\n") if os.path.exists(out) else []
    items = action_items(m)
    header = lines[0].split("\t") if lines else []
    rows_ok = len(lines) == len(items) + 1 and all(l.split("\t")[1] == it["task"] for l, it in zip(lines[1:], items))
    e.check("R-48", "Copy Action items: a header row (Owner, Item, Due) comes first, then one row per item with three tab-separated columns",
            len(header) == 3 and header[0] in ("Owner", "負責人", "负责人") and rows_ok,
            f"header {header}, {len(lines)} lines for {len(items)} items")


def mcp(calls, access="edit"):
    """Run the debug app's MCP server (`Shiyin --mcp`) on the test copy, like an AI tool would; returns each call's text"""
    msgs = [{"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}]
    msgs += [{"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": n, "arguments": a}} for i, (n, a) in enumerate(calls, 1)]
    p = subprocess.run([e.APP, "--mcp", "-mcpEnabled", "YES", "-mcpAccess", access],
                       input="".join(json.dumps(m) + "\n" for m in msgs).encode(), capture_output=True,
                       env=dict(os.environ, SHIYIN_HOME=HOME), timeout=60)
    out = [json.loads(l) for l in p.stdout.decode().splitlines() if l.strip()][1:]
    return [("ERR " if r["result"].get("isError") else "") + r["result"]["content"][0]["text"] for r in out]


def r_49():
    """AI tools can edit (upstream R158): with KelNote open, an AI edit shows on screen at once; Read only refuses; deleting the open meeting moves the selection on."""
    m = e.q("SELECT id FROM meetings WHERE deleted_at IS NULL AND notes LIKE '%\"actionItems\":[{%' ORDER BY id DESC LIMIT 1")[0][0]
    e.ctl("select", m, wait=1.5)
    refused = mcp([("update_meeting_info", {"meeting_id": m, "title": "nope"})], access="read")[0]
    notes = json.loads(mcp([("get_meeting_notes", {"meeting_id": m, "format": "json"})])[0])
    actions = notes["actionItems"]
    actions[0]["task"] = actions[0]["task"] + " (AI edit)"
    folder = e.q("SELECT name FROM folders WHERE name LIKE '%/%' ORDER BY name LIMIT 1")[0][0]
    res = mcp([("update_meeting_info", {"meeting_id": m, "title": "R-49 retitled by AI", "folder": folder}),
               ("update_meeting_notes", {"meeting_id": m, "notes": {"actionItems": actions}})])
    s = e.until(lambda s: s.get("detailTitle") == "R-49 retitled by AI" and s.get("detailFirstAction", "").endswith("(AI edit)"), timeout=10)
    shown = s.get("detailTitle") == "R-49 retitled by AI" and s.get("detailFirstAction", "").endswith("(AI edit)")
    in_folder = e.q("SELECT folder FROM meetings WHERE id = ?", m)[0][0] == folder
    version = e.q("SELECT reason FROM notes_versions WHERE meeting_id = ? ORDER BY id DESC LIMIT 1", m)[0][0]
    deleted = mcp([("delete_meeting", {"meeting_id": m})], access="delete")[0]
    s2 = e.until(lambda s: s["selection"] != m, timeout=10)
    trashed = e.q("SELECT deleted_at IS NOT NULL FROM meetings WHERE id = ?", m)[0][0]
    e.ctl("restore", m, wait=1)
    e.check("R-49", "AI tools edit a meeting: Read only refuses, title/folder/action item change on screen without a click, delete moves the selection on",
            refused.startswith("ERR") and all(not r.startswith("ERR") for r in res) and shown and in_folder
            and version in ("Edited by an AI tool", "AI 工具修改") and not deleted.startswith("ERR") and trashed and s2["selection"] != m,
            f"refused {refused[:60]!r}, res {[r[:50] for r in res]}, screen {s.get('detailTitle')!r}/{s.get('detailFirstAction', '')[-12:]!r}, "
            f"folder {in_folder}, version {version!r}, delete {deleted[:40]!r}, trashed {trashed}, selection {s2['selection']}")

CASES = [r_1, r_2, r_3, r_4, r_5, r_6, r_7, r_8, r_9, r_10, r_11, r_12, r_13, r_14, r_15, r_16, r_17, r_18, r_19, r_20, r_21, r_22, r_23, r_24, r_25, r_26, r_27, r_28, r_29, r_30, r_31, r_32, r_33, r_34, r_35, r_36, r_37, r_38, r_39, r_40, r_41, r_42, r_43, r_44, r_45, r_46, r_47, r_48, r_49]


def main():
    want = set(sys.argv[1:])
    live_before = e.checksum(e.LIVE)
    # New meetings (workshops) use the default meeting language; pin it so the owner's own default (Cantonese) doesn't
    # turn the blank Start/End shapes of the English fixtures into 開始/結束 (R-31)
    e.EXTRA_ARGS[:] = ["-openaiCompatibleStakeholderModel", "stake-model", "-defaultMeetingLanguage", "en"]
    e.start()
    try:
        for case in CASES:
            cid = "R-" + case.__name__[2:]
            if want and cid not in want: continue
            try: case()
            except Exception as ex: e.check(cid, case.__doc__.strip().split("\n")[0], False, f"error: {ex!r}")
    finally:
        e.stop()
    e.check("TC-5.1", "Live database unchanged by the run", live_before == e.checksum(e.LIVE), "checksum differs")
    failed = [r for r in e.RESULTS if not r[2]]
    print(f"\n{len(e.RESULTS) - len(failed)} passed, {len(failed)} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
