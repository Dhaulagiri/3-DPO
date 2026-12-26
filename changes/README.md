# Changes not yet released

Each change that people using the app would notice adds one file here, named for the change, such as `bambu-account.md`:

```
---
kind: feature
---
Settings has a Bambu account section, where you can sign in and see the filaments in the printer.
```

`kind` is one of:

- `fix`: something that did not work now does.
- `feature`: something new, or something that works differently.
- `major`: a change that stops something that used to work, such as designs that older versions cannot open.

Write the text for the people who use the app, in a sentence or two: what they will see, not how it was done. It is what the update window shows them.

`scripts/release.sh` gathers the notes into `CHANGELOG.md` and the release, suggests the version from the largest kind (`major`, then `feature`, then `fix`), and removes them. Changes to tests, scripts and the site need no note.
