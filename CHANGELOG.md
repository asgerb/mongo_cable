# Changelog

## Unreleased

- Drop the unused `activejob` dependency.
- Require Ruby >= 3.1 and Mongoid >= 8.1.6 (the first Mongoid releases that support Rails 7.2).
- Remove leftover Rails plugin scaffolding (empty Railtie, empty routes file, empty `app/` directories, `isolate_namespace`).

## 0.1.0

- Initial version: a MongoDB-backed Action Cable subscription adapter, ported from Solid Cable, that stores broadcasts in a Mongoid collection and delivers them by polling.
