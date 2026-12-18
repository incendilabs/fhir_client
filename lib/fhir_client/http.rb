require 'faraday'
require 'faraday/follow_redirects'

module FHIR
  module HTTP
    # Faraday decodes the query string of a request URL into a params hash and
    # re-encodes it before sending. Both built-in encoders alter FHIR searches:
    # NestedParamsEncoder collapses repeated parameters (date=ge..&date=le..)
    # and FlatParamsEncoder sorts and re-escapes them. FHIR::Client builds its
    # URLs itself, so this encoder sends the query string exactly as given.
    module RawQueryEncoder
      RAW = '__fhir_client_raw_query__'.freeze

      def self.decode(query)
        query.nil? || query.empty? ? {} : { RAW => query }
      end

      def self.encode(params)
        return nil if params.nil? || params.empty?
        return params[RAW] if params.size == 1 && params.key?(RAW)

        Faraday::FlatParamsEncoder.encode(params)
      end
    end

    # Follows redirects for GET and HEAD only, as rest-client did. Other verbs
    # return the 3xx response to the caller.
    class FollowSafeRedirects < Faraday::FollowRedirects::Middleware
      METHODS = %i[get head].freeze

      def call(env)
        METHODS.include?(env[:method]) ? super : app.call(env)
      end
    end

    MAX_REDIRECTS = 10 # rest-client's default

    def self.connection(proxy: nil)
      Faraday.new(
        proxy: proxy,
        headers: { 'User-Agent' => "fhir_client/#{FHIR::Client::VERSION}" },
        request: { params_encoder: RawQueryEncoder }
      ) do |f|
        f.use FollowSafeRedirects, limit: MAX_REDIRECTS, standards_compliant: true
        f.adapter Faraday.default_adapter
      end
    end

    # Response headers as a plain hash with lowercase, hyphenated string keys and
    # string values, e.g. { 'content-type' => 'application/fhir+json' }.
    def self.normalize_headers(headers)
      return {} if headers.nil?

      headers.to_h.each_with_object({}) do |(k, v), h|
        h[k.to_s.downcase.tr('_', '-')] = v.is_a?(Array) ? v.first.to_s : v.to_s
      end
    end
  end
end
