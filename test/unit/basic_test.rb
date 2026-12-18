require_relative '../test_helper'

class BasicTest < Test::Unit::TestCase
  def client
    @client ||= FHIR::Client.new("http://basic-test.com/fhir/", fhir_version: :r4)
  end

  def test_client_initialization
    assert !client.use_format_param, 'Using _format instead of [Accept] headers.'
  end

  def test_client_requires_an_explicit_fhir_version
    assert_raise(ArgumentError) { FHIR::Client.new('http://version-required.test') }
  end

  def test_auto_client_rejects_versioned_operations_before_detection
    auto_client = FHIR::Client.new('http://autodetect.test', fhir_version: :auto)

    error = assert_raise(ClientException) { auto_client.fhir_namespace }
    assert_equal 'FHIR version has not been detected', error.message

    error = assert_raise(ClientException) do
      auto_client.read(FHIR::Patient, 'example')
    end
    assert_equal 'FHIR version has not been detected', error.message
  end

  def test_set_basic_auth_auth
    client.set_basic_auth('client', 'secret')

    assert client.use_oauth2_auth == false
    assert client.use_basic_auth == true
    assert client.security_headers == {"Authorization"=>"Basic Y2xpZW50OnNlY3JldA=="}
    assert_kind_of Faraday::Connection, client.client
  end

  def test_bearer_token_auth
    client.set_bearer_token('secret_token')

    assert client.use_oauth2_auth == false
    assert client.use_basic_auth == true
    assert client.security_headers == {"Authorization"=>"Bearer secret_token"}
    assert_kind_of Faraday::Connection, client.client

  end

  def test_oauth2_token_auth
    stub_request(:post, /token_path/).to_return(status: 200, body: '{"access_token" : "valid_token"}', headers: {'Content-Type' => 'application/json'})

    client.set_oauth2_auth("client", "secret", "authorize_path", "token_path")

    assert client.use_oauth2_auth == true
    assert client.use_basic_auth == false
    assert client.security_headers == {}

    assert client.client.client.site == "http://basic-test.com/fhir/"
  end

  def test_oauth2_token_auth_custom
    stub_request(:post, /token_path/).to_return(status: 200, body: '{"access_token" : "valid_token"}', headers: {'Content-Type' => 'application/json'})

    client.set_oauth2_auth("client", "secret", "authorize_path", "token_path", "http://custom-test.com/fhir/")

    assert client.use_oauth2_auth == true
    assert client.use_basic_auth == false
    assert client.security_headers == {}

    assert client.client.client.site == "http://custom-test.com/fhir/"
  end

  def test_client_logs_without_response
    # This used to provide a NoMethodError:
    # undefined method `request' for nil:NilClass
    # on the line which logs the request/response, because Response was nil
    format_headers = { format: :json}
    stubbed_path = 'Patient/1234'
    [false, true].each do |use_auth|
      client.use_oauth2_auth = use_auth
      %i[get delete head].each do |method|
        # Faraday reports an open timeout as ConnectionFailed, a read timeout as TimeoutError
        stub = stub_request(method, /basic-test/).to_timeout
        assert_raise(Faraday::ConnectionFailed) do
          client.send(method, stubbed_path, format_headers)
          assert_requested stub
        end
        stub = stub_request(method, /basic-test/).to_raise(Net::ReadTimeout)
        assert_raise(Faraday::TimeoutError) { client.send(method, stubbed_path, *(%i[post put patch].include?(method) ? [FHIR::Patient.new] : []), format_headers) }
        stub = stub_request(method, /basic-test/).to_raise(SocketError)
        assert_raise(Faraday::ConnectionFailed) do
          client.send(method, stubbed_path, format_headers)
          assert_requested stub
        end
      end
      %i[post put patch].each do |method|
        # Faraday reports an open timeout as ConnectionFailed, a read timeout as TimeoutError
        stub = stub_request(method, /basic-test/).to_timeout
        assert_raise(Faraday::ConnectionFailed) do
          client.send(method, stubbed_path, FHIR::Patient.new, format_headers)
          assert_requested stub
        end
        stub = stub_request(method, /basic-test/).to_raise(Net::ReadTimeout)
        assert_raise(Faraday::TimeoutError) { client.send(method, stubbed_path, *(%i[post put patch].include?(method) ? [FHIR::Patient.new] : []), format_headers) }
        stub = stub_request(method, /basic-test/).to_raise(SocketError)
        assert_raise(Faraday::ConnectionFailed) do
          client.send(method, stubbed_path, FHIR::Patient.new, format_headers)
          assert_requested stub
        end
      end
    end
  end
end
