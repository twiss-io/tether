# Contributing to Tether

Start with the [developer guide](docs/developer-guide.md). For a bug, include a short reproduction, expected behavior, platform versions, app revision and whether the connection was direct or relayed. Use synthetic data. Report security concerns through [the private channel](SECURITY.md).

1. Fork the repository and create a focused branch.
2. Add a regression test for a bug or a small behavioral test for a new feature. For protocol changes, check both new and older peers, reconnects and revoked permissions.
3. Run the relevant Swift, relay, website and iOS checks from the developer guide. Mention hardware checks you could not run.
4. Keep generated Xcode projects, local configuration, secrets, screenshots of real data, captures, binaries and live pairing links out of the diff. Review staged files before pushing.
5. Update documentation for any visible behavior change. Include a short demo with fictional data for UI changes and explain how Reduce Motion and VoiceOver behave.
6. Open a pull request against main with the motivation, changes, test results and known limitations.

Keep new permissions optional, scoped and reversible. When an action can change data, make its destination and cancellation behavior explicit. Contributions are distributed under the project’s [MIT license](LICENSE).
