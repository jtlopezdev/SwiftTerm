# SwiftTerm for Moon Rabbit

The `moon-rabbit` branch carries the SwiftTerm changes used by [Moon Rabbit](https://github.com/jtlopezdev/moon-rabbit). Moon Rabbit records the exact integration commit in [Config/SwiftTermRevision](https://github.com/jtlopezdev/moon-rabbit/blob/main/Config/SwiftTermRevision).

The initial integration starts at upstream SwiftTerm commit `b30669619244453a66b14a6b10ec859e3016d6fd` and imports the patches from Moon Rabbit commit [`bac5e22`](https://github.com/jtlopezdev/moon-rabbit/tree/bac5e22/Config). The initial SwiftTerm source tree matches that pinned checkout with all 13 patches applied.

Keep published integration commits in branch history so every shipped Moon Rabbit pin remains fetchable. Start each upstream contribution on its own branch from SwiftTerm's `main`.

## Licenses

Upstream SwiftTerm retains its [MIT license](LICENSE). Moon Rabbit's original changes on this branch are copyright (c) 2026 James Lopez and are licensed under the [GNU General Public License v3.0 or later](LICENSE-MoonRabbit).
