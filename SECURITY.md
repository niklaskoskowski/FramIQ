# Security

Please report vulnerabilities privately through
[GitHub security advisories](https://github.com/niklaskoskowski/FramIQ/security/advisories/new), not in a public issue.

Photos and face data never leave the Mac. The app makes one kind of network connection: it asks GitHub for the latest
release and, if the user agrees, downloads it. This can be turned off in the settings.

An update is installed only if its SHA-256 matches the one GitHub publishes for the file, and if bundle ID, build number
and code signature are intact. Builds are signed ad hoc, so trust rests on GitHub and on write access to this repository,
not on an Apple developer identity.

Only the latest version is supported.
