# Security policy

## Reporting a vulnerability
Please **don't open a public issue** for a security problem. Use GitHub's private vulnerability reporting on this
repository: the **Security** tab → **Report a vulnerability**. You'll get an answer as soon as the maintainer can;
this is a one-person, spare-time project, so please allow a few days.

Useful in a report: what's affected (script, doc, template), how to reproduce it, the impact, and any fix you suggest.

## Scope
- In scope: the scripts, templates and docs in this repository, including advice in the docs that would make a
  setup less safe.
- Out of scope: vulnerabilities in OpenClaw, Lume, macOS, Ubuntu, Telegram or the model providers. Report those to
  their own projects. If such a bug affects this template's advice, tell us too, so we can update the docs.

## Supported versions
There is no release yet. Fixes go into the `main` branch only.

## If you leaked a key using this template
Rotate it at the provider right away (docs/operations.md, "Rotating a key"), then remove it from your history.
