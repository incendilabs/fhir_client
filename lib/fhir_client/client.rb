require_relative 'http'
require 'nokogiri'
require 'addressable/uri'
require 'oauth2'
module FHIR
  class Client
    include FHIR::Sections::History
    include FHIR::Sections::Crud
    include FHIR::Sections::Tags
    include FHIR::Sections::Feed
    include FHIR::Sections::Search
    include FHIR::Sections::Operations
    include FHIR::Sections::Transactions
    include FHIR::VersionManagement

    attr_accessor :reply
    attr_accessor :use_format_param
    attr_accessor :use_basic_auth
    attr_accessor :use_oauth2_auth
    attr_accessor :security_headers
    attr_accessor :client

    attr_accessor :default_format
    attr_reader :fhir_version
    attr_accessor :cached_capability_statement
    attr_accessor :additional_headers
    attr_accessor :proxy
    attr_accessor :exception_class

    attr_accessor :use_accept_header
    attr_accessor :use_accept_charset
    attr_accessor :use_return_preference

    # Call method to initialize FHIR client. This method must be invoked
    # with a valid base server URL prior to using the client.
    #
    # @param base_service_url Base service URL for FHIR Service.
    # @param fhir_version Explicit FHIR version or :auto for metadata detection.
    # @param default_format Default Format Mime type
    # @return
    #
    def initialize(base_service_url, fhir_version:, default_format: FHIR::Formats::ResourceFormat::RESOURCE_JSON, proxy: nil)
      @base_service_url = base_service_url
      FHIR.logger.info "Initializing client with #{@base_service_url}"
      @use_format_param = false
      @use_accept_header = true
      @use_accept_charset = true
      @default_format = default_format
      @fhir_version = nil
      @use_return_preference = false
      @return_preference = FHIR::Formats::ReturnPreferences::REPRESENTATION
      @exception_class = ClientException
      @proxy = proxy

      if fhir_version == :auto
        @fhir_version = :auto
      else
        use_fhir_version(fhir_version)
      end

      set_no_auth
    end

    def default_json
      @default_format = versioned_format_class(:json)
    end

    def default_xml
      @default_format = versioned_format_class(:xml)
    end

    def use_stu3
      @fhir_version = :stu3
      @default_format = versioned_format_class
    end

    def use_dstu2
      @fhir_version = :dstu2
      @default_format = versioned_format_class
    end

    def use_r4
      @fhir_version = :r4
      @default_format = versioned_format_class
    end

    def use_r4b
      @fhir_version = :r4b
      @default_format = versioned_format_class
    end

    def use_r5
      @fhir_version = :r5
      @default_format = versioned_format_class
    end

    def use_fhir_version(fhir_version)
      case fhir_version
      when :r4
        use_r4
      when :r4b
        use_r4b
      when :r5
        use_r5
      when :stu3
        use_stu3
      when :dstu2
        use_dstu2
      else
        raise ClientException, "Unsupported FHIR version: #{fhir_version}"
      end
    end

    #
    # Instructs the client to specify the minimal Prefer Header where applicable
    def use_minimal_preference
      @use_return_preference = true
      @return_preference = FHIR::Formats::ReturnPreferences::MINIMAL
    end

    #
    # Instructs the client to specify the representation Prefer Header where applicable
    def use_representation_preference
      @use_return_preference = true
      @return_preference = FHIR::Formats::ReturnPreferences::REPRESENTATION
    end

    def detect_version
      cap = capability_statement
      raise ClientException, 'Unable to detect server FHIR version from metadata' unless cap

      use_fhir_version(fhir_version_for(cap.fhirVersion))
      # Should update the default_format when changing fhir_version
      @default_format = versioned_format_class
      FHIR.logger.info("Detecting server FHIR version as #{@fhir_version} via metadata")
      @fhir_version
    end

    # Set the client to use no authentication mechanisms
    def set_no_auth
      FHIR.logger.info 'Configuring the client to use no authentication.'
      @use_oauth2_auth = false
      @use_basic_auth = false
      @security_headers = {}
      @client = FHIR::HTTP.connection(proxy: proxy)
    end

    # Set the client to use HTTP Basic Authentication
    def set_basic_auth(client, secret)
      FHIR.logger.info 'Configuring the client to use HTTP Basic authentication.'
      token = Base64.strict_encode64("#{client}:#{secret}")
      value = "Basic #{token}"
      @security_headers = { 'Authorization' => value }
      @use_oauth2_auth = false
      @use_basic_auth = true
      @client = FHIR::HTTP.connection(proxy: proxy)
    end

    # Set the client to use Bearer Token Authentication
    def set_bearer_token(token)
      FHIR.logger.info 'Configuring the client to use Bearer Token authentication.'
      value = "Bearer #{token}"
      @security_headers = { 'Authorization' => value }
      @use_oauth2_auth = false
      @use_basic_auth = true
      @client = FHIR::HTTP.connection(proxy: proxy)
    end

    # Set the client to use OpenID Connect OAuth2 Authentication
    # client -- client id
    # secret -- client secret
    # authorize_path -- absolute path of authorization endpoint
    # token_path -- absolute path of token endpoint
    def set_oauth2_auth(client, secret, authorize_path, token_path, site = nil)
      FHIR.logger.info 'Configuring the client to use OpenID Connect OAuth2 authentication.'
      @use_oauth2_auth = true
      @use_basic_auth = false
      @security_headers = {}
      options = {
        site: site || @base_service_url,
        authorize_url: authorize_path,
        token_url: token_path,
        raise_errors: true
      }
      client = OAuth2::Client.new(client, secret, options)
      client.connection.proxy(proxy) unless proxy.nil?
      @client = client.client_credentials.get_token
    end

    # Get the OAuth2 server and endpoints from the capability statement
    # (the server should not require OAuth2 or other special security to access
    # the capability statement).
    # <rest>
    #   <mode value="server"/>
    #   <documentation value="All the functionality defined in FHIR"/>
    #   <security>
    #   <extension url="http://fhir-registry.smarthealthit.org/StructureDefinition/oauth-uris">
    #     <extension url="register">
    #       <valueUri value="https://authorize-dstu2.smarthealthit.org/register"/>
    #     </extension>
    #     <extension url="authorize">
    #       <valueUri value="https://authorize-dstu2.smarthealthit.org/authorize"/>
    #     </extension>
    #     <extension url="token">
    #       <valueUri value="https://authorize-dstu2.smarthealthit.org/token"/>
    #     </extension>
    #   </extension>
    #   <service>
    #     <coding>
    #       <system value="http://hl7.org/fhir/vs/restful-security-service"/>
    #       <code value="OAuth2"/>
    #     </coding>
    #     <text value="OAuth version 2 (see oauth.net)."/>
    #   </service>
    #   <description value="SMART on FHIR uses OAuth2 for authorization"/>
    # </security>
    def get_oauth2_metadata_from_conformance(strict=true)
      options = {
        authorize_url: nil,
        token_url: nil
      }
      begin
        capability_statement.rest.each do |rest|
          if strict
            rest.security.service.each do |service|
              service.coding.each do |coding|
                next unless coding.code == 'SMART-on-FHIR'
                 options.merge! get_oauth2_metadata_from_service_definition(rest)
              end
            end
          else
            options.merge! get_oauth2_metadata_from_service_definition(rest)
          end
        end
      rescue => e
        FHIR.logger.error "Failed to locate SMART-on-FHIR OAuth2 Security Extensions: #{e.message}"
      end
      options.delete_if { |_k, v| v.nil? }
      options.clear if options.keys.size != 2
      options
    end

    def get_oauth2_metadata_from_service_definition(rest)
      oauth_extension = 'http://fhir-registry.smarthealthit.org/StructureDefinition/oauth-uris'
      authorize_extension = 'authorize'
      token_extension = 'token'
      options = {
        authorize_url: nil,
        token_url: nil
      }
      rest.security.extension.find{|x| x.url == oauth_extension}.extension.each do |ext|
        case ext.url
        when authorize_extension
          options[:authorize_url] = ext.value
        when "#{oauth_extension}\##{authorize_extension}"
          options[:authorize_url] = ext.value
        when token_extension
          options[:token_url] = ext.value
        when "#{oauth_extension}\##{token_extension}"
          options[:token_url] = ext.value
        end
      end
      options
    end

    # Method returns a capability statement for the system queried.
    def capability_statement(format = @default_format)
      conformance_statement(format)
    end

    # Method returns a conformance statement for the system queried.
    # @return
    def conformance_statement(format = @default_format)
      if @cached_capability_statement.nil? || format != @default_format
        try_conformance_formats(format)
      end
      @cached_capability_statement
    end

    def try_conformance_formats(default_format)
      formats = [FHIR::Formats::ResourceFormat::RESOURCE_XML,
                 FHIR::Formats::ResourceFormat::RESOURCE_JSON,
                 FHIR::Formats::ResourceFormat::RESOURCE_XML_DSTU2,
                 FHIR::Formats::ResourceFormat::RESOURCE_JSON_DSTU2,
                 'application/xml',
                 'application/json']
      formats.insert(0, default_format)

      @cached_capability_statement = nil

      formats.each do |frmt|
        reply = get 'metadata', fhir_headers({accept: "#{frmt}"})
        next unless reply.code == 200

        version = capability_fhir_version(reply.body)
        next unless version

        use_fhir_version(fhir_version_for(version))
        capability_class = if @fhir_version == :dstu2
                             FHIR::DSTU2::Conformance
                           else
                             versioned_resource_class(:CapabilityStatement)
                           end
        @cached_capability_statement = parse_reply(capability_class, frmt, reply)
        if @cached_capability_statement
          @default_format = frmt
          break
        end
      end
      @default_format = default_format if @default_format.nil?
      @default_format
    end

    def resource_url(options)
      fhir_namespace
      FHIR::ResourceAddress.resource_url(options, @use_format_param)
    end

    def full_resource_url(options)
      @base_service_url + resource_url(options)
    end

    def fhir_headers(options = {})
      FHIR::ResourceAddress.fhir_headers(options, additional_headers, @default_format, @use_accept_header, @use_accept_charset)
    end

    def parse_reply(klass, format, response)
      FHIR.logger.debug "Parsing response with {klass: #{klass}, format: #{format}, code: #{response.code}}."
      namespace = resource_namespace_for(klass)
      if klass && namespace != fhir_namespace
        raise ClientException, "Resource class #{klass} does not match client FHIR version #{@fhir_version}"
      end

      format = response_format(response, format)
      response.response_format = format
      return nil if response.body.nil? || response.body.empty?

      res = nil
      begin
        parser = format.include?('xml') ? namespace.const_get(:Xml) : namespace.const_get(:Json)
        res = format.include?('xml') ? parser.from_xml(response.body) : parser.from_json(response.body)
        res.client = self unless res.nil?
      rescue => e
        message = "Failed to parse #{format} as resource #{klass}: #{e.message}"
        FHIR.logger.debug(message)
        res = nil
      end
      res
    end

    def strip_base(path)
      path.gsub(@base_service_url, '')
    end

    def reissue_request(request)
      request_method = request[:method] || request['method']
      url = request[:url] || request['url']
      headers = request[:headers] || request['headers']
      payload = request[:payload] || request['payload']
      return if request_method.nil?

      request_method = request_method.to_sym
      if [:get, :delete, :head].include?(request_method)
        method(request_method).call(url, headers)
      elsif [:post, :put].include?(request_method)
        unless payload.nil?
          resource = versioned_resource_class.from_contents(payload)
        end
        method(request_method).call(url, resource, headers)
      end
    end

    private

    def response_format(response, fallback)
      headers = response.response && response.response[:headers]
      content_type = headers&.detect do |key, _value|
        key.to_s.tr('_', '-').casecmp('content-type').zero?
      end&.last

      (content_type || fallback).to_s.split(';').first.strip.downcase
    end

    def capability_fhir_version(body)
      return nil if body.nil?

      begin
        json = JSON.parse(body)
        return json['fhirVersion']
      rescue JSON::ParserError
        document = Nokogiri::XML(body)
        version = document.at_xpath('//*[local-name()="fhirVersion"]')
        version && version['value']
      end
    end

    def fhir_version_for(version)
      case version.to_s
      when /\A4\.0\./
        :r4
      when /\A4\.3\./
        :r4b
      when /\A5\.0\.\d+\z/
        :r5
      when /\A3\.0\./
        :stu3
      when /\A1\.0\./
        :dstu2
      else
        raise ClientException, "Unsupported FHIR version reported by server: #{version}"
      end
    end

    def base_path(path)
      if path.start_with?('/')
        if @base_service_url.end_with?('/')
          @base_service_url.chop
        else
          @base_service_url
        end
      else
        @base_service_url + '/'
      end
    end

    # Extract the request payload in the specified format, defaults to XML
    def request_payload(resource, headers)
      if headers
        format_specified = headers['Content-Type']
        if format_specified.nil?
          resource.to_xml
        elsif format_specified.downcase.include?('xml')
          resource.to_xml
        elsif format_specified.downcase.include?('json')
          resource.to_json
        else
          resource.to_xml
        end
      else
        resource.to_xml
      end
    end

    def request_patch_payload(patchset, format)
      if format == FHIR::Formats::PatchFormat::PATCH_JSON
        patchset.each do |patch|
          # remove the resource name from the patch path, since the JSON representation doesn't have that
          patch[:path] = patch[:path].slice(patch[:path].index('/')..-1)
        end
        patchset.to_json
      elsif format == FHIR::Formats::PatchFormat::PATCH_XML
        builder = Nokogiri::XML::Builder.new(encoding: 'UTF-8') do |xml|
          patchset.each do |patch|
            xml.diff do
              # TODO: support other kinds besides just replace
              xml.replace(patch[:value], sel: patch[:path] + '/@value') if patch[:op] == 'replace'
            end
          end
        end
        builder.to_xml
      else
        patchset
      end
    end

    def clean_headers(headers)
      headers.delete_if { |k, v| (k.nil? || v.nil?) }
      FHIR::ResourceAddress.convert_symbol_headers(headers)
    end

    def get(path, headers = {})
      url = Addressable::URI.parse(build_url(path)).to_s
      headers = clean_headers(headers) unless headers.empty?
      perform(:get, url, headers)
    end

    def post(path, resource, headers)
      url = URI(build_url(path)).to_s
      headers = clean_headers(headers)
      perform(:post, url, headers, resource && request_payload(resource, headers))
    end

    def put(path, resource, headers)
      url = URI(build_url(path)).to_s
      headers = clean_headers(headers)
      perform(:put, url, headers, resource && request_payload(resource, headers))
    end

    def patch(path, patchset, headers)
      url = URI(build_url(path)).to_s
      headers = clean_headers(headers)
      perform(:patch, url, headers, request_patch_payload(patchset, headers['Content-Type']))
    end

    def delete(path, headers)
      url = URI(build_url(path)).to_s
      perform(:delete, url, clean_headers(headers))
    end

    def head(path, headers)
      url = URI(build_url(path)).to_s
      headers = clean_headers(headers) unless headers.empty?
      perform(:head, url, headers)
    end

    # Sends one request and stores the result in @reply as a FHIR::ClientReply.
    #
    # Responses of any status, 4xx and 5xx included, produce a reply. Network
    # failures raise Faraday::Error subclasses (Faraday::TimeoutError,
    # Faraday::ConnectionFailed, Faraday::SSLError), except an SSL failure on
    # GET, which produces a reply with a nil code and the error as its body.
    def perform(method, url, headers, payload = nil)
      FHIR.logger.info "#{method.to_s.upcase}: #{url}"
      oauth2 = @client.is_a?(OAuth2::AccessToken)
      headers.merge!(@security_headers) unless oauth2 || @security_headers.blank?
      req = {
        method: method,
        url: url,
        path: url.gsub(@base_service_url, ''),
        headers: headers,
        payload: payload
      }

      begin
        response = oauth2 ? oauth2_request(method, url, headers, payload) : @client.run_request(method, with_scheme(url), payload, headers)
      rescue Faraday::SSLError => e
        raise unless method == :get

        FHIR.logger.error "SSL Error: #{url}"
        return @reply = FHIR::ClientReply.new(req, { code: nil, headers: nil, body: e.message }, self)
      rescue => e
        FHIR.logger.debug "#{method.to_s.upcase} - Request: #{url} failed! No response from server: #{e}"
        raise
      end

      res = {
        code: response.status,
        headers: FHIR::HTTP.normalize_headers(response.headers),
        body: response.body.to_s
      }
      if url.end_with?('/metadata')
        FHIR.logger.debug "#{method.to_s.upcase} - Request: #{req}, Response: [too large]"
      else
        FHIR.logger.debug "#{method.to_s.upcase} - Request: #{req}, Response: #{res[:body].dup.force_encoding('UTF-8')}"
      end
      @reply = FHIR::ClientReply.new(req, res, self)
    end

    # rest-client sent scheme-less URLs ("server/fhir/Patient") as http://; keep
    # doing so. The reply still records the URL as the client built it.
    def with_scheme(url)
      %r{\A[a-z][a-z0-9+.-]*://}i.match?(url) ? url : "http://#{url}"
    end

    # OAuth2::AccessToken raises OAuth2::Error for error statuses
    # (raise_errors: true); the response it carries becomes the reply.
    def oauth2_request(method, url, headers, payload)
      @client.request(method, url, headers: headers, body: payload)
    rescue OAuth2::Error => e
      raise if e.response.nil?

      e.response
    end

    def build_url(path)
      if /^\w+:\/\//.match? path
        path
      else
        "#{base_path(path)}#{path}"
      end
    end
  end
end
