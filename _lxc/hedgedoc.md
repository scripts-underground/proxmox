---
slug: hedgedoc
title: HedgeDoc
tags: [collaboration, markdown]
logo: /assets/logos/hedgedoc.webp
by: alexindigo
repo: https://github.com/hedgedoc/hedgedoc
site: https://hedgedoc.org
port: 80
cpu: 2
ram: 2048
disk: 8
maintainer: alexindigo
---

HedgeDoc is a collaborative markdown editor. Real-time editing, versioning, code highlighting, LaTeX math — think Google Docs for markdown, running on your own hardware. SQLite backend.

## Notes

- Settings are in `/opt/hedgedoc/config.json`; notes are in `/opt/hedgedoc/data` and uploads in `/opt/hedgedoc/public/uploads`.
- Set `domain` in the configuration when you serve HedgeDoc under a hostname.
