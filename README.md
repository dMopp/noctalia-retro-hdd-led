# noctalia-retro-hdd-led

Development repo for the Noctalia plugin [`dmopp/retro-hdd-led`](retro-hdd-led/README.md).

- `retro-hdd-led/` - the plugin, laid out for
  [noctalia-dev/community-plugins](https://github.com/noctalia-dev/community-plugins)
  (submit that directory as is).
- `i18n/de.json` - German strings. Community plugins ship `translations/en.json`
  only; other languages go through [Noctalia Translate](https://i18n.noctalia.dev),
  so enter these there once the plugin is merged.

Local use:

```sh
noctalia msg plugins source add retro-hdd-led-local path ~/coding-projects/noctalia-retro-hdd-led
noctalia msg plugins enable dmopp/retro-hdd-led
```

Tests (not part of the plugin directory):

```sh
nix shell nixpkgs#luau -c sh tests/run.sh
```

Written with help from Claude Code.
