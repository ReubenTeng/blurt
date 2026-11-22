<img src="assets/icon.svg" width="64" height="64" alt="">

# Blurt

*Say it. It's typed. Nothing leaves your Mac.*

Local-first voice dictation for macOS (Apple Silicon): hold **Fn**, talk, release — cleaned-up text appears in whatever app you're using. Speech recognition and the cleanup LLM run entirely on-device.

See [PLAN.md](PLAN.md) for architecture and roadmap.

```sh
swift build                 # build everything (Command Line Tools are enough)
swift run blurt-tests       # run tests
scripts/bundle.sh           # produce dist/Blurt.app
```
