# Shell setup

Personal Linux/WSL shell, editor, and AI-tool configuration managed with
[GNU Stow](https://www.gnu.org/software/stow/) and shell bootstrap scripts.

## Bootstrap

Preview, then install the bootstrap baseline:

```sh
./bootstrap.sh --dry-run
./bootstrap.sh
```

Run `./bootstrap.sh --help` for additional options.

To add configuration or tools, pass one `--package ID` option per registry ID
in `scripts/package-registry.sh` and preview with `--dry-run` before applying.

## Repository layout

- `docs/` contains the canonical human-readable documentation.
- Root package directories contain configuration deployed under `$HOME`.
- `scripts/` and `bootstrap.sh` install tools and generated content.
- `tests/` contains bootstrap and repository lint checks.

## Documentation

Browse [`docs/`](docs/) for package setup, configuration, and usage notes.

AI agents must follow [`AGENTS.md`](AGENTS.md).
