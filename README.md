# Bok

A personal assistant for one iPhone and a private server. The SwiftUI app handles chat,
voice and device data. The Python service runs conversations, account sync and background work.

## Try it offline

On a Mac with Xcode 26 and XcodeGen, run from the repository root.

```sh
cd ios
xcodegen generate
open Parallax.xcodeproj
```

Run **Parallax** on an iOS 26 simulator. Open **Library → Discoveries → The last train home**
to try an interactive example without an account. For individual controls, run **DesignLab**.

## Connect a server

Follow [installation](docs/deploy.md) for the server, models and device signing.
[Account setup](docs/setup.md) is optional. Review [access and background work](docs/tools.md)
before granting access to real data.

[HTTP API](docs/contract.md) · [Development and tests](docs/engineering.md)
