# Security

Please report vulnerabilities privately through
[GitHub security advisories](https://github.com/niklaskoskowski/FramIQ/security/advisories/new), not in a public issue.

Photos and face data never leave the Mac. The app goes online for two things only:

- It asks GitHub for the latest release and, if the user agrees, downloads it. This can be turned off in the settings.
- When people are turned on for the first time, it downloads the SFace model from OpenCV's GitHub repository. The file is
  only used if it matches a fixed SHA-256.

Recognizing people is off by default and turned on per project. "Gesichtsdaten löschen" removes names, assignments and face
vectors from the project and from its backups. Portable project files (`.iq`) never contain them.

An update is installed only if its SHA-256 matches the one GitHub publishes for the file, and if bundle ID, build number
and code signature are intact. Builds are signed ad hoc, so trust rests on GitHub and on write access to this repository,
not on an Apple developer identity.

Only the latest version is supported.
