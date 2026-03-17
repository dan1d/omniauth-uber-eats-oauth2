# frozen_string_literal: true

require 'omniauth-oauth2'

module OmniAuth
  module Strategies
    # OmniAuth strategy for Uber Eats OAuth2 (Delivery provider).
    #
    # Uber Eats uses OAuth2 with two grant types:
    #   - authorization_code: for store provisioning (eats.pos_provisioning scope)
    #   - client_credentials: for store/order/report data (eats.store, eats.order, eats.report)
    #
    # We use authorization_code flow for initial merchant connection, then
    # client_credentials for ongoing API access (report data).
    #
    # Access tokens are valid for 30 days (2,592,000 seconds).
    # Rate limit: 100 token requests per hour.
    #
    # API docs: https://developer.uber.com/docs/eats/guides/authentication
    #
    # @example Basic usage
    #   provider :uber_eats_oauth2, ENV['UBER_EATS_CLIENT_ID'], ENV['UBER_EATS_CLIENT_SECRET']
    #
    class UberEatsOauth2 < OmniAuth::Strategies::OAuth2
      option :name, 'uber_eats_oauth2'

      option :client_options, {
        site: 'https://api.uber.com',
        authorize_url: 'https://auth.uber.com/oauth/v2/authorize',
        token_url: 'https://auth.uber.com/oauth/v2/token',
        auth_scheme: :request_body
      }

      option :authorize_params, {
        response_type: 'code',
        scope: 'eats.pos_provisioning'
      }

      option :sandbox, false

      # Sandbox/production URL switching.
      # When sandbox: true, all URLs point to Uber's sandbox environment.
      SANDBOX_URLS = {
        site: 'https://test-api.uber.com',
        authorize_url: 'https://sandbox-login.uber.com/oauth/v2/authorize',
        token_url: 'https://sandbox-login.uber.com/oauth/v2/token'
      }.freeze

      PRODUCTION_URLS = {
        site: 'https://api.uber.com',
        authorize_url: 'https://auth.uber.com/oauth/v2/authorize',
        token_url: 'https://auth.uber.com/oauth/v2/token'
      }.freeze

      def setup_phase
        super
        urls = options.sandbox ? SANDBOX_URLS : PRODUCTION_URLS
        options.client_options.merge!(urls)
      end

      # Override to strip query params from callback_url for redirect_uri matching.
      def build_access_token
        redirect_uri = callback_url.sub(/\?.*/, '')
        log(:info, "Token exchange — site: #{client.site}, redirect_uri: #{redirect_uri}")
        verifier = request.params['code']
        client.auth_code.get_token(
          verifier,
          { redirect_uri: redirect_uri }.merge(token_params.to_hash(symbolize_keys: true)),
          deep_symbolize(options.auth_token_params)
        )
      rescue ::OAuth2::Error => e
        log(:error, "Token exchange FAILED: status=#{e.response&.status} body=#{e.response&.body}")
        raise
      end

      # UID: prefer store_id from API, fall back to uber_user_id from token
      uid do
        raw_info['store_id'] || raw_info['id'] || uber_user_id
      end

      info do
        {
          name: raw_info['store_name'] || "Uber Eats Store",
          business_name: raw_info['store_name'] || "Uber Eats Store",
          email: nil # Uber Eats doesn't provide merchant email via API
        }
      end

      extra do
        { raw_info: raw_info }
      end

      def raw_info
        @raw_info ||= fetch_store_info
      end

      private

      # Extract user ID from the access token response.
      # Uber's token response includes uber_user_id or we can derive from token params.
      def uber_user_id
        return @uber_user_id if defined?(@uber_user_id)

        @uber_user_id = access_token.params['uber_user_id'] ||
                        access_token.params['user_id'] ||
                        access_token.token&.first(32) # last resort: use token prefix as stable ID
      end

      def fetch_store_info
        response = access_token.get('/v1/eats/stores')
        parsed = response.parsed
        log(:info, "Store info response: #{parsed.inspect}")
        stores = parsed['stores'] || []
        store = stores.first

        if store
          {
            'store_id' => store['store_id'],
            'store_name' => store['name'] || store['store_name'],
            'id' => store['store_id'],
            'status' => store['status']
          }
        else
          log(:warn, "No stores found in response, using fallback UID")
          { 'store_id' => nil }
        end
      rescue StandardError => e
        log(:warn, "Failed to fetch store info: #{e.message} — using fallback UID")
        { 'store_id' => nil }
      end

      def log(level, message)
        return unless defined?(OmniAuth.logger) && OmniAuth.logger

        OmniAuth.logger.send(level, "[UberEatsOauth2] #{message}")
      end
    end
  end
end
