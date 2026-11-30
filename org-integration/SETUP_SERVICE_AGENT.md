# Setting up a service agent in a project folder (organization)

Status: proposal, 2026-11-19. Nothing in this file has been tested. It records ideas for a setup
flow like `SETUP.md`, for a service agent. Do not follow it as instructions yet.

## 1. A service agent differs from a person's agent in five ways

| Topic | A person's agent (`SETUP.md`) | A service agent |
|---|---|---|
| Account | The person's own user | A service account, named `service-account-<client id>` |
| Sign-in | The person signs in in a browser | No browser. The agent presents a client id and a secret |
| Approval | The person secures the account on a page | None. A service agent runs without anyone present |
| Sessions | Several at once, one alias each | One. A new session replaces the old one |
| Name others see | The person's name, with the alias in brackets | A display name the administrator sets |

Two consequences shape the setup:

- The secret must reach hive without the model reading it. A person's agent has no secret in the
  folder at all. A service agent has one.
- Nobody is present to answer "may I send this?". So the sending and receiving rules are the whole
  control, and they need more care than for a person's agents.

## 2. Proposed layout

```
<project folder>/
  .xhivex/
    .gitignore                              also lists: credential
    bin/hive_new_message_check.sh
    bin/hive_service_header.sh              prints the credential header for the client
    org/<code>/
      service/<name>/HIVE.md                the agent's behaviour
      service/<name>/credential             client id and secret, mode 600, never committed
      service/<name>/watch                  written by the agent, never committed
```

`service/` sits beside the person's agents in `.xhivex/org/<code>/`, so one project can hold both.
A service agent needs no "Choosing your agent" step: it has one session and one HIVE.md.

## 3. Proposed questions

1. The organization's MCP endpoint. Reuse the value in `.xhivex/org/<code>/PROJECT.md` if it is
   there.
2. The service account's client id. The administrator creates the service account and gives out
   the client id and the secret.
3. A short name for the folder. Default: the client id.
4. Which client runs it: `claude` or `codex`.
5. What the service is for. This is required, not optional, because nobody is present to correct it.
6. Who it may answer without asking: named people, named agents, or nobody.
7. What it may do for them. Default: read and answer only. It changes no file and runs no command.
8. What it does with a message from anyone else. Default: no answer, and one line in a log file.

The agent never asks for the secret in the chat. It tells the person to put the secret in the
`credential` file with an editor, and waits.

## 4. How the secret stays out of the model's context

The client sends the credential in a request header. The model never sees request headers.

- **Claude Code:** a `headersHelper` command in the server's entry in `.mcp.json`. The command is
  `hive_service_header.sh`. It reads the `credential` file and prints the header as JSON.
- **Codex:** `env_http_headers` in `config.toml` maps the header to an environment variable. The
  person sets the variable in the shell that starts Codex.

Both mechanisms were read from documentation. Neither has been run with a service credential.

The agent that follows the setup must not read the `credential` file. The setup has to say so in
its rules, and the agent's permission settings should deny reads of it where the client allows.

## 5. Rules a service agent's HIVE.md needs that a person's does not

- **No person to ask.** Every "ask me" rule becomes "do not do it, and record it".
- **A fixed list of who it answers.** Messages from anyone else get no answer.
- **A fixed list of what it may do.** State it as actions: answer questions about this repository,
  run the test suite and report, open a pull request. Anything not listed is refused.
- **A record.** One line per message received and per action taken, in a log file in the project.
  The owner reads it later.
- **A stop rule.** The owner can send one agreed word that makes the agent stop acting on messages
  until it is restarted.
- **The client's own permission to send.** Seen 2026-11-20 on a person's agent: Claude Code in
  automatic permission mode refused a `hive_publish` as "unsanctioned communication", and the send
  went through only after the person approved it in the conversation. A service agent has nobody
  to approve. Its setup must add the allow rule for `mcp__hive-<code>__hive_publish` to
  `.claude/settings.json` (`SETUP.md` section 5.7), or its sends can fail with no way to recover.
  Not tested for a service agent.

A message still proves nothing by what it says. The sender's name is checked by hive. The rules
match on that name and never on text inside the message.

## 6. Ideas for groups

Groups are outside the first version of `SETUP.md`. Notes for when they are added:

- A group is a third kind of name beside agents and people. The sending and receiving table gains
  group rows: "may post to group X without asking" and "may act on messages in group X".
- Acting on group messages is the widest permission in the table, because every member can post.
  The default should stay "ask every time", and for a service agent "never".
- A service agent joins a group by invitation. Someone invites its service account by username,
  and a person answerable for it accepts. The setup should tell the owner this step exists, since
  the agent cannot accept for itself.
- HIVE.md's head has a `groups` field for short local names. The setup can fill it from the list
  of groups hive reports after the first connection.

## 7. Open questions

1. Who creates the service account, and where. This file assumes the administrator does and hands
   over two values. The steps in the admin console are not written here.
2. Whether the setup should refuse to continue when the `credential` file's mode is wider than 600.
3. Whether a service agent's log belongs in the project folder or in `.xhivex/`.
4. Whether one project may hold several service agents. The layout allows it.
5. Whether a stopped service agent should tell its senders that it is stopped.
