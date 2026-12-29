# Security

Please report vulnerabilities privately through
[GitHub security advisories](https://github.com/niklaskoskowski/FramIQ/security/advisories/new), not in a public issue.

The app sends no photos and no face data anywhere on its own. It goes online for two things only:

- It asks GitHub for the latest release and, if the user agrees, downloads it. This can be turned off in the settings.
- When people are turned on for the first time, it downloads the SFace model from OpenCV's GitHub repository. The file is
  only used if it matches a fixed SHA-256.

Recognizing people is off by default and turned on per project. "Gesichtsdaten löschen" removes names, assignments and face
vectors from the project and from its backups. Portable project files (`.iq`) never contain them.

## Web server

FramIQ can show the open project in a browser. This is off until the user turns it on, and it ends when the project is closed.

- At first only this Mac can connect. Devices in the same network have to be allowed separately. That connection is plain
  HTTP, so anyone who can read the network traffic can also read the access code and the photos. Use it only in networks you trust.
- The photographer's area needs an access code that changes with every start. It is not reachable through the public address.
- Client galleries need an unguessable link and a PIN, contain only the released photos as reduced JPEGs without metadata, and
  expire. They work only through the public HTTPS address the user enters (for example a Tailscale tunnel) or on this Mac.
- After five wrong codes or PINs the login is locked, for longer each time. Requests with a foreign host name are refused.
- A gallery saved as a folder has no protection. Whoever has the folder sees the photos.

What was learned about the user's taste and style is stored in `~/Library/Application Support/FramIQ/Learned`. It consists of
scores, slider values and image features, not of photos or faces. An exported style file contains slider values and image features.

An update is installed only if its SHA-256 matches the one GitHub publishes for the file, and if bundle ID, build number
and code signature are intact. Builds are signed ad hoc, so trust rests on GitHub and on write access to this repository,
not on an Apple developer identity.

macOS normally lets an app load only libraries signed by the same developer. FramIQ has to turn this check off
(`disable-library-validation`), because it has no developer certificate and because its license requires that LibRaw and
Lensfun can be replaced. A program that can already write into the app could therefore add its own code.

RAW files macOS does not know are read by LibRaw, which runs inside of the app. Open such files only from sources you trust.

Only the latest version is supported.
