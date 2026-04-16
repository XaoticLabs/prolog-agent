# prolog-agent

A minimal coding agent written in Prolog. Inspired by https://www.mihaileric.com/The-Emperor-Has-No-Clothes/ 

## What it does

Give it a natural-language task at the `You:` prompt and it will talk to the model, call the tools it needs, and either keep going or answer you directly.

Three tools are exposed to the model:

- `read_file` — read a file's contents
- `list_files` — list the contents of a directory
- `edit_file` — create a file, overwrite it, or do a string-replace edit

## Why Prolog

Prolog has a long history in artificial intelligence research. It is a declarative language powered by formal logic. I have been wondering, with all the talk of formal verification,
and with the direction we are heading with optimizing for the unique way LLMs function, if Prolog might have something to offer. Plus, who writes anything in Prolog? I thought it would be fun.

## Install

Requires [SWI-Prolog](https://www.swi-prolog.org/) (tested on the current stable):

```sh
brew install swi-prolog
```

You also need a Z.ai API key. The harness reads it from the `ZAI_API_KEY` environment variable (`harness.pl:8-9`). `config.pl` is loaded first and is a convenient place to set it.
You could use another key or service, but will have to make changes to the `harness.pl` to support a different api.

```prolog
% config.pl
:- setenv('ZAI_API_KEY', 'your-key-here').
```

Alternatively export it in your shell:

```sh
export ZAI_API_KEY=your-key-here
```

## Run

```sh
swipl harness.pl
```

Then at the `?-` prompt:

```prolog
?- run_coding_agent_loop.
```

You'll see the system prompt printed, followed by `You: `. Type a request (e.g. `list the files in this directory and summarise what they do`) and hit enter.

## Layout

- `harness.pl` — the whole agent: HTTP client, tool definitions, tool-line parser, REPL loop
- `config.pl` — local API-key setup (gitignored)`

## Caveats

- `edit_file` does a literal `sub_string/5` match on `old_content`. If the string isn't unique in the file, the first occurrence wins; if it isn't present, the call fails and the agent sees a Prolog error.
- There's no sandboxing. The agent can read and write anything the `swipl` process can.
- The tool-line parser (`parse_tool_line/2`) assumes each tool call sits on its own line starting with `tool:` and that the arguments are valid JSON on that same line. Multi-line JSON will not parse.
- Model and endpoint are hard-coded; change `zai_url/1` and the `model:` field in `execute_llm_call/2` to point elsewhere.
