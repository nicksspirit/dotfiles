---
name: ignore-git-lines
description: Use when a user wants changes to selected lines in a tracked file ignored by Git, especially for machine-local configuration that should not appear in diffs or commits.
---

# Ignore selected tracked-file changes

Use a Git clean filter. `.gitignore` excludes paths, not lines.

1. **Inspect first.** Read the file, check its tracked baseline with `git show HEAD:path`, and identify the exact fields or lines that may vary. Preserve unrelated changes.
2. **Choose scope.** Use `.git/info/attributes` plus `git config --local` for one clone. Use `.gitattributes` and documented filter setup only when the rule should be shared.
3. **Normalize, do not blindly delete.** A clean filter transforms the working file into a stable canonical form for Git comparison and staging. For plain text, a targeted `sed` substitution can normalize a value. For structured formats such as JSON, preserve valid syntax and formatting; replacing a value is safer than deleting a property line.
4. **Match the tracked baseline.** The canonical output must match the existing index blob byte-for-byte when only ignored values differ. Preserve whitespace and final-newline behavior. Do not stage a normalization merely to make status look clean.
5. **Verify.** Run `git check-attr filter -- path`, compare `git hash-object --path=path path` for values that should be ignored, and inspect `git diff -- path`. Confirm unrelated edits remain visible. Remember: the file remains tracked; the filter only removes selected changes from Git's cleaned view.
6. **Explain scope and undo.** State that local rules do not travel with the repository. To undo, remove the relevant `.git/info/attributes` entry and unset its local filter config with `git config --local --unset filter.NAME.clean`.

Example for local JSON settings, replacing volatile values with their committed values:

```sh
# .git/info/attributes
config/settings.json filter=local-settings

# .git/config
[filter "local-settings"]
    clean = sed -E 's/("hideThinkingBlock":[[:space:]]*)(true|false)/\1false/; s/("defaultThinkingLevel":[[:space:]]*)"[^"]*"/\1"medium"/'
```

Use an exact path-specific rule where possible. Do not use a broad deletion expression such as `sed '/pattern/d'` on JSON: removing a property can leave invalid JSON or alter commas. Also note that every `git add` runs the clean filter, so commits contain the canonicalized form of the selected values.
