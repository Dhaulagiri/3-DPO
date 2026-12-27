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

Write the text for the people who use the app, in a sentence or two: what they will see, not how it was done. If something that used to work no longer does, say so. It is what the update window shows them.

`scripts/release.sh` gathers the notes into `CHANGELOG.md` and the release, and removes them. The version is the date of the release, whatever the notes say. Changes to tests, scripts and the site need no note.
