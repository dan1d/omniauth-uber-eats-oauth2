# frozen_string_literal: true

require 'spec_helper'

RSpec.describe OmniAuth::Strategies::UberEatsOauth2 do
  let(:app) { ->(_env) { [200, {}, ['OK']] } }
  let(:strategy) { described_class.new(app, 'client_id', 'client_secret') }

  describe 'default options' do
    it 'has the correct name' do
      expect(strategy.options.name).to eq 'uber_eats_oauth2'
    end

    it 'uses the correct site' do
      expect(strategy.options.client_options[:site]).to eq 'https://api.uber.com'
    end

    it 'uses the correct authorize URL' do
      expect(strategy.options.client_options[:authorize_url]).to eq 'https://auth.uber.com/oauth/v2/authorize'
    end

    it 'uses the correct token URL' do
      expect(strategy.options.client_options[:token_url]).to eq 'https://auth.uber.com/oauth/v2/token'
    end

    it 'uses request_body auth scheme' do
      expect(strategy.options.client_options[:auth_scheme]).to eq :request_body
    end
  end

  describe 'authorize params' do
    it 'includes response_type code' do
      expect(strategy.options.authorize_params[:response_type]).to eq 'code'
    end

    it 'includes eats.pos_provisioning scope' do
      expect(strategy.options.authorize_params[:scope]).to eq 'eats.pos_provisioning'
    end
  end

  describe 'sandbox option' do
    it 'defaults to false' do
      expect(strategy.options[:sandbox]).to be false
    end
  end

  describe 'sandbox mode (sandbox: true)' do
    let(:sandbox_strategy) { described_class.new(app, 'client_id', 'client_secret', sandbox: true) }

    before { sandbox_strategy.setup_phase }

    it 'uses auth.uber.com for token URL (not sandbox-login.uber.com)' do
      expect(sandbox_strategy.options.client_options[:token_url]).to eq 'https://auth.uber.com/oauth/v2/token'
    end

    it 'uses auth.uber.com for authorize URL (not sandbox-login.uber.com)' do
      expect(sandbox_strategy.options.client_options[:authorize_url]).to eq 'https://auth.uber.com/oauth/v2/authorize'
    end

    it 'uses sandbox-api.uber.com as site' do
      expect(sandbox_strategy.options.client_options[:site]).to eq 'https://sandbox-api.uber.com'
    end
  end

  describe 'production mode (sandbox: false)' do
    before { strategy.setup_phase }

    it 'uses auth.uber.com for token URL' do
      expect(strategy.options.client_options[:token_url]).to eq 'https://auth.uber.com/oauth/v2/token'
    end

    it 'uses auth.uber.com for authorize URL' do
      expect(strategy.options.client_options[:authorize_url]).to eq 'https://auth.uber.com/oauth/v2/authorize'
    end

    it 'uses api.uber.com as site' do
      expect(strategy.options.client_options[:site]).to eq 'https://api.uber.com'
    end
  end

  describe 'uid, info, extra' do
    let(:access_token) { instance_double(OAuth2::AccessToken) }
    let(:parsed_data) do
      {
        'stores' => [
          {
            'store_id' => 'uber-store-abc123',
            'name' => 'Pizza Palace',
            'status' => 'ACTIVE'
          }
        ]
      }
    end
    let(:response) { instance_double(OAuth2::Response, parsed: parsed_data) }

    before do
      allow(strategy).to receive(:access_token).and_return(access_token)
      allow(access_token).to receive(:get).with('/v1/eats/stores').and_return(response)
    end

    describe '#uid' do
      it 'returns the store_id' do
        expect(strategy.uid).to eq 'uber-store-abc123'
      end
    end

    describe '#info' do
      it 'returns store name as name' do
        expect(strategy.info[:name]).to eq 'Pizza Palace'
      end

      it 'returns store name as business_name' do
        expect(strategy.info[:business_name]).to eq 'Pizza Palace'
      end

      it 'returns nil for email' do
        expect(strategy.info[:email]).to be_nil
      end
    end

    describe '#extra' do
      it 'includes raw_info with store_id' do
        expect(strategy.extra[:raw_info]).to be_a(Hash)
        expect(strategy.extra[:raw_info]['store_id']).to eq 'uber-store-abc123'
      end

      it 'includes store status' do
        expect(strategy.extra[:raw_info]['status']).to eq 'ACTIVE'
      end
    end

    context 'when store uses store_name key instead of name' do
      let(:parsed_data) do
        {
          'stores' => [
            {
              'store_id' => 'uber-store-xyz',
              'store_name' => 'Burger Joint',
              'name' => nil,
              'status' => 'ACTIVE'
            }
          ]
        }
      end

      it 'falls back to store_name' do
        expect(strategy.info[:name]).to eq 'Burger Joint'
      end
    end

    context 'when stores array is empty' do
      let(:parsed_data) { { 'stores' => [] } }

      it 'returns nil for uid' do
        expect(strategy.uid).to be_nil
      end

      it 'returns nil for name' do
        expect(strategy.info[:name]).to be_nil
      end
    end

    context 'when stores key is missing' do
      let(:parsed_data) { {} }

      it 'returns nil for uid' do
        expect(strategy.uid).to be_nil
      end
    end

    context 'when API call fails' do
      before do
        allow(access_token).to receive(:get).with('/v1/eats/stores').and_raise(StandardError.new('Connection refused'))
      end

      it 'returns a hash with nil store_id' do
        raw = strategy.raw_info
        expect(raw['store_id']).to be_nil
      end

      it 'logs a warning via OmniAuth.logger' do
        logger = instance_double(Logger)
        allow(OmniAuth).to receive(:logger).and_return(logger)
        allow(logger).to receive(:warn)

        strategy.raw_info

        expect(logger).to have_received(:warn).with(/Failed to fetch store info.*Connection refused/)
      end
    end
  end

  describe '#build_access_token' do
    let(:client) { instance_double(OAuth2::Client) }
    let(:auth_code) { instance_double(OAuth2::Strategy::AuthCode) }
    let(:token) { instance_double(OAuth2::AccessToken) }
    let(:rack_request) { instance_double(Rack::Request, params: { 'code' => 'auth_code_123' }) }

    before do
      allow(strategy).to receive_messages(client: client, request: rack_request,
                                          callback_url: 'https://example.com/callback?state=abc')
      allow(client).to receive_messages(auth_code: auth_code, site: 'https://api.uber.com')
      allow(strategy).to receive_messages(token_params: OmniAuth::Strategy::Options.new({}), deep_symbolize: {})
    end

    it 'strips query params from callback_url' do
      allow(auth_code).to receive(:get_token).and_return(token)

      result = strategy.build_access_token

      expect(result).to eq token
      expect(auth_code).to have_received(:get_token).with(
        'auth_code_123',
        hash_including(redirect_uri: 'https://example.com/callback'),
        {}
      )
    end

    it 'logs token exchange details' do
      allow(auth_code).to receive(:get_token).and_return(token)
      logger = instance_double(Logger)
      allow(OmniAuth).to receive(:logger).and_return(logger)
      allow(logger).to receive(:info)

      strategy.build_access_token

      expect(logger).to have_received(:info).with(/Token exchange.*redirect_uri/)
    end

    context 'when token exchange fails' do
      let(:oauth_response) { instance_double(OAuth2::Response, status: 401, body: 'Unauthorized') }
      let(:oauth_error) { OAuth2::Error.new(oauth_response) }

      before do
        allow(oauth_response).to receive_messages(parsed: {}, headers: {})
        allow(auth_code).to receive(:get_token).and_raise(oauth_error)
      end

      it 'logs the error and re-raises' do
        logger = instance_double(Logger)
        allow(OmniAuth).to receive(:logger).and_return(logger)
        allow(logger).to receive(:info)
        allow(logger).to receive(:error)

        expect { strategy.build_access_token }.to raise_error(OAuth2::Error)
        expect(logger).to have_received(:error).with(/Token exchange FAILED/)
      end
    end

    context 'when token exchange fails with nil response' do
      let(:oauth_error) do
        error = OAuth2::Error.allocate
        allow(error).to receive_messages(response: nil, message: 'connection failed')
        error
      end

      before do
        allow(auth_code).to receive(:get_token).and_raise(oauth_error)
      end

      it 'handles nil response safely in error logging' do
        expect { strategy.build_access_token }.to raise_error(OAuth2::Error)
      end
    end
  end

  describe '#log' do
    it 'does not raise when OmniAuth.logger is nil' do
      allow(OmniAuth).to receive(:logger).and_return(nil)

      access_token = instance_double(OAuth2::AccessToken)
      allow(access_token).to receive(:get).and_raise(StandardError, 'test')
      allow(strategy).to receive(:access_token).and_return(access_token)

      expect { strategy.uid }.not_to raise_error
    end
  end
end
