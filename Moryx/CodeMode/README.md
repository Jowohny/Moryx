# Code mode

When a request needs tools (your calendar, say), the 8B asks for them in a reply: usually with its own native
tool call (`<|tool_call_start|>[calendar_list_events(start='2026-12-16T00:00')]<|tool_call_end|>`), sometimes with
a short JavaScript block. Moryx turns a native call into JavaScript, runs the code in a locked-down sandbox, and
the result goes back to the 8B, which then answers in plain words.

## The files

| File | What it does |
| --- | --- |
| `CodeMode.swift` | The entry point, `CodeMode.run`, and the round loop. Also the request, event and result types. |
| `CodeModePrompt.swift` | Every piece of prompt text: the clock, the tool list, the rules, the "Result:" message and the final "answer now" nudge. |
| `CodeBlock.swift` | Reads a round: the 8B's native tool call (turned into JavaScript by a small parser) or the first fenced code block (any tag or none, `JS` or `js`, even on one line). Also the caption guard that keeps code and tool calls out of the caption. |
| `Sandbox.swift` | Runs the code in JavaScriptCore with only the shortlisted tools, plus the timeouts. |

Each file starts with its `Tunables`, the numbers and text you might want to change.

## The flow

1. **Prompt.** The system message is your base prompt and personality, then the current date, time and time zone,
   then each shortlisted tool's signature and description, then the rules (a tool call, one code block or a direct answer,
   only the listed functions, only what was asked, ask when unsure, short spoken answers, and what to say when a
   change is waiting on the confirm card).
2. **Round.** The 8B replies. Its reasoning is removed (`ThinkFilter`). The caption guard holds the first 12
   characters; if a ``` fence or `<|tool_call` shows up, nothing more from that round reaches the caption (a
   marker split across chunks is held back until it's clear). Otherwise the text streams to the caption as it
   arrives.
3. **Native tool call?** Whichever comes first, a tool call or a fence, is used. The list inside the markers
   (the end marker may be missing) is read by a parser, never run as code: `[name(k='v', n=1), name2(…)]` with
   keyword arguments only, and values that are strings ('…' or "…", with escapes), numbers, True/False/true/false,
   None/null, lists and dicts. The values are written back out as JSON, and the call names must be plain
   identifiers, so the generated JavaScript is only `return await name({json})`, or
   `return await Promise.all([…])` for several calls. A reply that opens with a bare `[name(` list, without
   the markers, counts as a call too, and the caption shows none of it; text like "[laughs] sure" is still an
   answer. Lists and dicts nest at most 32 deep. A call it can't read isn't the answer: the 8B gets
   `Result: {"error":"could not read tool call: <reason>"}` and can try again.
4. **No code?** That's the answer. Done. (A fence or tool-call marker with nothing usable isn't an answer,
   because the caption already stopped there: the 8B is told to answer in plain words instead.)
5. **Code?** The sandbox runs it. Its return value (or an error) goes back to the 8B as `Result: <json>`, cut to
   2000 characters with `…(truncated)` so a big result can't overflow the 8B's context. Next round.
6. **Too many rounds.** After 3 rounds of code, the 8B is told "Answer now in plain words, no code." If it still
   writes code, the result carries an error.

Round 1 thinks as hard as the request's effort level allows; later rounds use the low level.

## The sandbox

- A brand-new JavaScript engine for every run, used only on its own background queue, never the main thread. It's
  freed when the run ends (the self-test checks this), so rounds don't pile up memory.
- The only globals added are the shortlisted tools, as async functions: `calendar_list_events({...})`. Anything
  else, like a tool that wasn't shortlisted, is a `ReferenceError` that goes back to the 8B. There's no `fetch`,
  no timers and no files.
- A tool that returns `{"error": ...}` throws inside the code; uncaught, the run's result is that error.
- Timeouts: one tool call gets 10 seconds; the whole run gets 20. A runaway loop like `while (true) {}` is stopped
  after 3 seconds of running. Waiting on a tool doesn't count, and real code needs only milliseconds.
- Memory: JavaScriptCore has no memory cap, and a loop that allocates can eat gigabytes in a second. While code
  runs, a watchdog checks every 20 ms. If Moryx's memory has grown more than 256 MB since the run started, it stops
  the code, and the 8B gets `{"error":"memory limit"}`.
- The watchdog is JavaScriptCore's execution time limit (a private but exported function), set to one 20 ms tick
  and re-armed each tick.
- Closing Moryx mid-run cancels it: no more tool calls start, and `CodeMode.run` throws `CancellationError`.

## What the caller provides

`CodeMode` knows nothing about the 8B or the tool gate. The caller passes in:

- `call(tool, inputJSON)`: runs one tool through the guard rails and returns its JSON.
- `generate(messages, maxTokens, thinkBudget)`: streams the 8B's reply.
- `events`: gets the caption text and the round number as they happen.

That's also how the self-test runs code mode without loading the 8B.
