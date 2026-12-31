# Changelog

All notable changes to the D SDK (`email-validation`). The format follows [Keep a
Changelog](https://keepachangelog.com/en/1.1.0/) and the SDK uses [Semantic Versioning](https://semver.org/): a new
vocabulary value, option or operation is a minor release; a removed or renamed public name is a major one.

## [1.0.3] - 2026-12-31

### Security

- Security fixes. Please update to 1.0.3.

## [1.0.2] - 2026-12-30

### Changed

- The README's first bulk example waits for the job, saves the results and stops with an error when the job did not
  complete. Only the version number changes in the code.

## [1.0.1] - 2026-12-30

### Fixed

- README: the command without dub is quoted, so it works in PowerShell too. The code is as in 1.0.0.

## [1.0.0] - 2026-12-27

The first version. Tested with LDC 1.43.0 on macOS and
Linux. It needs Phobos only, and libcurl at run time.

### Added

- `Client` with `validate`, `credits`, `usage` and `status`.
- `Client.bulk` with `create` from a list, `createFromFile` and `createFromContent`, `get`, `start`, `cancel`, `wait`,
  `results`, `eachPiece` and `download`, which goes on where an earlier call was cut.
- An exception class for each kind of failure, all of the family `EmailValidationException`.
- `verifyWebhook` and `signWebhook` (the Standard Webhooks scheme).
- The API's words as lists: `statuses`, `reasons`, `actions` and more.
- The server's certificate and host name are always checked, and redirects are never followed.
- `region` takes `us` or `eu`; a blank or any other text is refused.
- A bulk create sends an `Idempotency-Key`, the same on every attempt of one call, so a list sent again after a lost
  answer makes one job and is charged once. It is retried after a network failure or a timeout, and after a `409` with
  `Retry-After` (the first upload is still being stored). `idempotencyKey` sets your own key, for a program that may run
  twice.
- A `429` or `503` that is not our own answer, such as a proxy's page, never sends a check, a start or a cancel again.
- A transport is a delegate, so you can bring your own HTTP client.
