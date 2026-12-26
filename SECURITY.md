# Reporting a security issue

Tether is an early release. Fixes target the current main branch and the next Mac release. There is no designated long-term support branch yet.

Use [GitHub private vulnerability reporting](https://github.com/twiss-io/tether/security/advisories/new) for issues involving device access, pairing, data exposure, approvals, the extension or the relay. If reporting is unavailable, open a public issue requesting a private channel without describing the vulnerability.

Include the revision, affected OS versions, expected and observed behavior, impact and a reproduction using a test account and fake data. Remove credentials, QR codes, screenshots of real desktops, relay addresses, device identities, home paths, API keys and private prompts. Test only with devices and services you own or have permission to test.

## Deployment boundaries

- Pairing grants meaningful access to a logged-in desktop. Share a pairing code only with your own phone. Revoke lost devices from the Mac.
- Folder grants restrict the file browser and coding job selection independently. They cannot limit what a user controlling the desktop sees or clicks.
- A wake phrase can be spoken by anyone nearby. Keep listening off in shared spaces and enable both confirmation options.
- Treat model responses, external pages and repository contents as untrusted. Inspect changes before merging them. Do not leave destructive workflows unattended.
- Keep relay passwords, APNs provider keys, signing identities and provider credentials outside version control and shared directories. Never distribute a provider key in a build.
- Local history, attachments, saved files and backups may retain sensitive material. Use disposable data during development. Private Mode cannot reverse completed effects.
- The website is a simulation served independently of the relay and desktop executable. Never upload an entire development directory as a website.

If you suspect unintended access, enter Private Mode, quit the app, revoke affected pairings and rotate any exposed credentials using the relevant service. Review agent changes and shared files before reconnecting.
