require_relative '../test_helper'

# Pins the observable HTTP transport behaviour of FHIR::Client (request/response
# hash shape, error handling, auth headers, redirects) independently of the
# underlying HTTP library.
class HttpTransportTest < Test::Unit::TestCase
  BASE = 'http://transport-test.com/fhir'.freeze

  RESPONSE_HEADERS = {
    'Content-Type' => 'application/fhir+json',
    'ETag' => 'W/"1"',
    'Location' => "#{BASE}/Patient/foo/_history/1",
    'Last-Modified' => 'Tue, 01 Dec 2026 10:00:00 GMT'
  }.freeze

  def client
    @client ||= FHIR::Client.new(BASE, fhir_version: :r4)
  end

  def patient
    FHIR::Patient.new(id: 'foo', active: true)
  end

  def outcome
    FHIR::OperationOutcome.new(issue: [{ severity: 'error', code: 'not-found' }])
  end

  def assert_normalized_headers(reply)
    headers = reply.response[:headers]
    assert_kind_of Hash, headers
    headers.each_key { |k| assert_equal k.downcase, k, "header key #{k} should be lowercase" }
    assert_equal 'application/fhir+json', headers['content-type']
    assert_equal 'W/"1"', headers['etag']
    assert_equal "#{BASE}/Patient/foo/_history/1", headers['location']
    assert_equal 'Tue, 01 Dec 2026 10:00:00 GMT', headers['last-modified']
  end

  def assert_request_shape(reply, method, path)
    assert_equal method, reply.request[:method]
    assert_equal "#{BASE}/#{path}", reply.request[:url]
    assert_equal "/#{path}", reply.request[:path]
    assert_kind_of Hash, reply.request[:headers]
  end

  def test_response_headers_and_request_shape_for_every_verb
    stub_request(:any, %r{transport-test\.com/fhir/Patient/foo})
      .to_return(status: 200, body: patient.to_json, headers: RESPONSE_HEADERS)
    json = { 'Content-Type' => 'application/fhir+json' }

    replies = {
      get: client.send(:get, 'Patient/foo', json.dup),
      post: client.send(:post, 'Patient/foo', patient, json.dup),
      put: client.send(:put, 'Patient/foo', patient, json.dup),
      patch: client.send(:patch, 'Patient/foo', [{ op: 'replace', path: 'Patient/active', value: false }],
                         { 'Content-Type' => FHIR::Formats::PatchFormat::PATCH_JSON }),
      delete: client.send(:delete, 'Patient/foo', json.dup),
      head: client.send(:head, 'Patient/foo', json.dup)
    }

    replies.each do |method, reply|
      assert_equal 200, reply.code, "#{method} code"
      assert_equal '200', reply.response[:code].to_s, "#{method} raw code"
      assert_request_shape(reply, method, 'Patient/foo')
      assert_normalized_headers(reply)
    end
    assert_equal patient.to_json, replies[:get].response[:body]
    assert_equal patient.to_json, replies[:post].request[:payload]
  end

  def test_request_headers_keep_their_casing
    stub_request(:post, %r{transport-test}).to_return(status: 201, headers: RESPONSE_HEADERS)
    reply = client.create(patient)
    assert reply.request[:headers].key?('Content-Type')
    assert reply.request[:headers].key?('Accept')
  end

  def test_error_statuses_return_a_reply_instead_of_raising
    [404, 410, 500].each do |status|
      stub_request(:any, %r{transport-test}).to_return(
        status: status, body: outcome.to_json, headers: { 'Content-Type' => 'application/fhir+json' }
      )

      reply = client.read(FHIR::Patient, 'missing')
      assert_equal status, reply.code
      assert_equal outcome.to_json, reply.body

      reply = client.create(patient)
      assert_equal status, reply.code
      assert_kind_of FHIR::OperationOutcome, reply.resource

      reply = client.destroy(FHIR::Patient, 'missing')
      assert_equal status, reply.code

      reply = client.update(patient, 'foo')
      assert_equal status, reply.code
      WebMock.reset!
    end
  end

  def test_basic_auth_header_is_sent_on_every_verb
    client.set_basic_auth('client', 'secret')
    assert_auth_header_sent('Basic Y2xpZW50OnNlY3JldA==')
  end

  def test_bearer_token_header_is_sent_on_every_verb
    client.set_bearer_token('secret_token')
    assert_auth_header_sent('Bearer secret_token')
  end

  def assert_auth_header_sent(value)
    stub = stub_request(:any, %r{transport-test}).with(headers: { 'Authorization' => value })
                                                  .to_return(status: 200, headers: RESPONSE_HEADERS)
    client.send(:get, 'Patient/foo', {})
    client.send(:post, 'Patient', patient, {})
    client.send(:put, 'Patient/foo', patient, {})
    client.send(:delete, 'Patient/foo', {})
    client.send(:head, 'Patient/foo', {})
    assert_requested stub, times: 5
  end

  def test_no_auth_sends_no_authorization_header
    stub_request(:get, %r{transport-test}).to_return(status: 200)
    client.send(:get, 'Patient/foo', {})
    assert_not_requested(:get, %r{transport-test}, headers: { 'Authorization' => /.*/ })
  end

  def test_oauth2_requests_send_bearer_and_build_a_reply
    stub_request(:post, %r{token_path}).to_return(
      status: 200, body: '{"access_token":"valid_token","patient":"123"}',
      headers: { 'Content-Type' => 'application/json' }
    )
    client.set_oauth2_auth('client', 'secret', 'authorize_path', 'token_path')
    assert_equal '123', client.client.params['patient']

    read_stub = stub_request(:get, "#{BASE}/Patient/foo")
                .with(headers: { 'Authorization' => 'Bearer valid_token' })
                .to_return(status: 200, body: patient.to_json, headers: RESPONSE_HEADERS)
    reply = client.read(FHIR::Patient, 'foo')
    assert_requested read_stub
    assert_equal 200, reply.code
    assert_kind_of FHIR::Patient, reply.resource
    assert_request_shape(reply, :get, 'Patient/foo')
    assert_normalized_headers(reply)

    stub_request(:post, "#{BASE}/Patient")
      .with(headers: { 'Authorization' => 'Bearer valid_token' })
      .to_return(status: 422, body: outcome.to_json, headers: { 'Content-Type' => 'application/fhir+json' })
    reply = client.create(patient)
    assert_equal 422, reply.code
    assert_kind_of FHIR::OperationOutcome, reply.resource
  end

  def test_get_follows_redirects
    stub_request(:get, "#{BASE}/Patient/old")
      .to_return(status: 302, headers: { 'Location' => "#{BASE}/Patient/foo" })
    stub_request(:get, "#{BASE}/Patient/foo")
      .to_return(status: 200, body: patient.to_json, headers: RESPONSE_HEADERS)

    reply = client.read(FHIR::Patient, 'old')
    assert_equal 200, reply.code
    assert_equal 'foo', reply.resource.id
  end

  def test_post_does_not_follow_redirects
    stub_request(:post, "#{BASE}/Patient")
      .to_return(status: 302, headers: { 'Location' => "#{BASE}/Patient/foo" })
    reply = client.create(patient)
    assert_equal 302, reply.code
    assert_not_requested(:get, "#{BASE}/Patient/foo")
  end

  def test_ssl_verification_failure_on_get_returns_a_reply
    stub_request(:get, %r{transport-test})
      .to_raise(OpenSSL::SSL::SSLError.new('certificate verify failed'))
    reply = client.send(:get, 'Patient/foo', {})
    assert_nil reply.response[:code]
    assert_match(/certificate verify failed/, reply.response[:body])
  end

  def test_query_string_is_sent_exactly_as_built
    sent = []
    adapter = Faraday::Adapter::Test::Stubs.new
    client.client.builder.handlers.pop # swap the real adapter for a recorder
    client.client.adapter(:test, adapter)
    adapter.get(%r{/Observation}) { |env| sent << env.url.query; [200, {}, ''] }

    query = 'date=ge2020-01-01&date=le2021-01-01&identifier=http://acme.org/mrn|123&' \
            '_include=Observation:subject&_include=Observation:performer&flag'
    client.send(:get, "Observation?#{query}", {})
    assert_equal [query], sent
  end

  def test_proxy_is_per_client_not_global
    proxied = FHIR::Client.new(BASE, fhir_version: :r4, proxy: 'http://proxy.example:3128')
    plain = FHIR::Client.new(BASE, fhir_version: :r4)
    assert_equal 'proxy.example', proxied.client.proxy.uri.host
    assert_nil plain.client.proxy
  end

  def test_reissue_request_round_trip
    stub_request(:any, %r{transport-test}).to_return(status: 200, body: patient.to_json, headers: RESPONSE_HEADERS)
    original = client.read(FHIR::Patient, 'foo')
    reissued = client.reissue_request(original.request)
    assert_equal 200, reissued.code
    assert_equal original.request[:url], reissued.request[:url]
    assert_requested(:get, "#{BASE}/Patient/foo", times: 2)
  end
end
