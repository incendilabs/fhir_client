# Changelog

## 6.0.0

- Replace the unmaintained `rest-client` with Faraday 2 (#17). The OAuth2 path
  already used Faraday, so every request now goes through one HTTP stack.
- **Breaking:** network failures now raise Faraday errors instead of
  RestClient errors: connection failures and open timeouts raise
  `Faraday::ConnectionFailed`, read timeouts raise `Faraday::TimeoutError`, and
  SSL failures outside GET raise `Faraday::SSLError`. All inherit from
  `Faraday::Error`.
- **Breaking:** `FHIR::Client#client` returns a `Faraday::Connection` (it
  returned the `RestClient` module) unless OAuth2 is configured, where it is
  still an `OAuth2::AccessToken`.
- `proxy:` now applies to that client only. Before, it set
  `RestClient.proxy`, a process-wide global, so every client in the process used it.
- `reply.response[:code]` is an Integer for every verb (it was a String for
  POST, PUT, PATCH, DELETE and HEAD).
- `set_basic_auth` stores the header without the trailing newline that
  `Base64.encode64` added; the value sent on the wire is unchanged.
- Requests send `User-Agent: fhir_client/<version>`.
- Unchanged: query strings are sent exactly as built, repeated search
  parameters included; GET and HEAD follow up to 10 redirects and other verbs
  do not; error statuses return a reply instead of raising; response header
  keys stay lowercase and hyphenated.

## 5.1.0

- Add explicit FHIR R5 client selection and `FHIR::R5` model routing.
- Parse R5 JSON, XML, error responses, Bundles, operations, transactions, and
  references without falling back to R4.
- Add metadata-based discovery for stable FHIR R5 `5.0.x` endpoints.
- Keep parsed resource clients instance-local so external references do not
  redirect later requests.

## 5.0.0

- Require `fhir_version:` when constructing `FHIR::Client`.
- Add explicit `fhir_version: :auto` metadata-based version detection.
- Add FHIR R4B client routing and parsing support.
