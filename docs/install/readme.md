# Installation and release documentation

Supported targets are Android, Windows desktop, and Web. Native iOS builds and
distribution are discontinued.

| Task | Guide |
| --- | --- |
| Set up Android and run on a device | [Android guide](../android_guide.md) |
| Check Windows prerequisites | [Windows requirements](requirements.md) |
| Install or uninstall on Windows | [Windows installation](installation_guide.md) |
| Build Windows/Android releases and publish release artifacts | [Release guide](release_guide.md) |
| Build the Windows installer | [Installer tooling](../../installer/readme.md) |
| Configure and validate Windows updates | [Automatic updates](auto_update_setup.md) |
| Build, package, install and validate Web/PWA, offline data and Push | [Web guide](web_guide.md) |
| Change the offline package, worker or notifications | [PWA implementation](pwa.md) |
| Investigate a specific release or deployment | [Release history](release_history.md) · [Web history](web_history.md) |

For code changes, follow [Windows update handling](../../lib/core/update/)
and [tests](../../test/core/update/), [Android packaging](../../tool/build_android_release.py),
or the [CI workflow](../../.github/workflows/flutter_ci.yml) and [tooling tests](../../tool/tests/).

Windows and Android artifacts use the release workflow. Web hosting is a separate
step; follow the Web guide for routing, HTTPS, and API origin requirements.
