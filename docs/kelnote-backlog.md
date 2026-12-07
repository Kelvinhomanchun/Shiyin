# KelNote backlog

Features the owner wants later. Not started. Each item says where it comes from and what porting it involves.

## Ask while recording (from upstream 5.7.0)

Added 2026-12-07 from the upstream watch report.

**What it is.** The right side of the recording screen gets a "My notes | Ask" switch. You can ask about the meeting so far. The answer uses the finished lines of the live transcript, your notes, bookmarks, reference files and screen text. Each answer says it is based on the live transcript, which isn't corrected and has no speaker names yet. Tap a source to scroll the live transcript to that line, which lights up for 3 seconds. Only one question runs at a time, and you can cancel it. The box is disabled, with the reason shown, when the live transcript is off, the AI tool isn't set up, or nobody has spoken yet. After the meeting the questions stay on the meeting's Ask tab, marked "asked while recording", and follow-up questions include them.

**Trade-offs to decide.**
- It sends the meeting so far to your AI service during the call.
- It shares the right side with My notes and the workshop question checklist.

**Upstream commits.** 1d6a8488 (Mac). 6ce9b241: `askLive` returns Bool, and the input keeps its text when nothing is sent. 9fcb4a18: the `askLive` hunk (refresh the AI-tool problem before sending). Planning: f81d68e3 (design §129, R154, D247). The Windows commits are 3a5fe47d, 40672b87 and efada39b; skip them.

**Porting notes (large).**
- Views/RecordingView.swift: upstream rewrites the right-column header where KelNote shows `WorkshopQuestionChecklist` and the 「我的筆記」 title. Decide how the checklist, notes and Ask share the column.
- Store/Asking.swift: adds `AskTarget.live` and QuestionRecord scope `"live"`. KelNote stores folder Q&A as `scope = "folder:<name>"`, so check every scope filter: folder history, the all-meetings list, and the stakeholder asks.
- Notes/AskPrompt.swift: adds `liveSystem`, `livePrompt` and `liveLines` (zh, en, ja). Check them against KelNote's own prompt edits.
- Store/AppModel.swift: adds `recordingSideTab`, which goes back to notes when recording starts. Views/AskTab.swift: adds the "asked while recording" label.
- shared/golden prompt files: skip or regenerate.
- Performance: upstream measured 40–70 ms main-thread gaps during an ask. Re-measure with KelNote's heavier recording screen.
- Tests: add a regression case that uses fake_ai with a delay. Upstream's DEBUG commands are `liveask`, `livejump` and `recordingtab`.
