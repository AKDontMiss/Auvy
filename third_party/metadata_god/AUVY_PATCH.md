# metadata_god 1.1.0, patched for Auvy

Upstream: https://pub.dev/packages/metadata_god (MIT, see LICENSE). Used
through `dependency_overrides` in Auvy's pubspec.yaml. The example app and
tests are left out; everything else is the published package byte for byte.

## The changes

`cargokit/gradle/plugin.gradle`, the task that runs Cargokit's build tool for
the Android libraries.

It called `project.exec { … }` from inside the task. Gradle 9 removed
`Project.exec` (and `javaexec`), so the Android build failed when that task
ran. Patched as flutter_rust_bridge's own copy of Cargokit already does: the
task declares an injected `ExecOperations` and runs both commands through it.
The commands, their arguments and environment are unchanged.

The same file read the app's compile SDK as `"android-36"` minus its prefix, as
a number. From API 37 the platform is named `"android-37.0"`, which isn't one,
so configuring the build failed; it now keeps only the major level. (The build
tool passes the value on but never uses it.)

`android/build.gradle` compiles against SDK 36 instead of 33: the Flutter
embedding's androidx libraries need 34 or later, and Android Gradle plugin 9
refuses a library compiled against less (marked "Auvy").

The Rust crate (`rust/`, `Cargo.toml`, `Cargo.lock`) is untouched.

## Updating

When metadata_god publishes a release with this fix (or moves to a newer
Cargokit), drop the override and this folder. Otherwise copy the new release
here, leave out `example/`, `test/` and `test_driver/`, and reapply the changes
above.
