# Repository Guidelines

## Project Structure & Module Organization

Markfern is a native Markdown and text editor for macOS 15.0 and newer. The agreed product scope is in `PLAN.md`. AppKit code and the entry point are in `Sources/`. The WebKit preview and its offline Markdown parser are in `Resources/`. Document associations are in `Info.plist`. Generated app bundles and build products live in `.build/`.

## Build, Test, and Development Commands

Install Xcode and JDK 21 and run commands from the workspace root. `make build` compiles and ad hoc signs the app bundle with a self-contained Java runtime. `make run` builds and launches it. `make check` verifies the bundle and runs command-line checks. `make check-preview` opens temporary windows and exercises the native editor and preview.

Use the app bundle at `.build/Markfern.app` for manual checks to avoid duplicate Finder registrations. See `RELEASING.md` for distribution signing and notarization.

## Coding Style & Naming Conventions

Use four-space indentation in Swift and JavaScript. Keep document persistence in the document class and preview behavior in the preview files. Treat the source text as the authority for line mappings. Keep third-party preview assets with their licenses under `Resources/Vendor/`.

## Testing Guidelines

The executable checks are in `Sources/Checks.swift`. Run them after changing file encoding, source mapping, or preview geometry. Check Finder file associations on the built app. For editor changes, verify both split layouts with a document that wraps very differently across the two panes.

## Commit & Pull Request Guidelines

Use short, imperative commit subjects such as `Document local setup`. In pull requests, describe the change and how you verified it. Link related issues when available and include screenshots for visible interface changes.
