require 'rails_helper'

RSpec.describe Proofing::LexisNexis::Ddp::ResponseRedacter do
  subject { described_class }

  let(:json) do
    Proofing::LexisNexis::Ddp::ResponseRedacter
      .redact(sample_hash)
  end

  describe 'self.redact' do
    let(:response_json) do
      {
        'unknown_key' => 'unknown',
        'agent_type' => 'browser_computer',
        'device_id' => 'exact-device-id',
        'fuzzy_device_id' => 'must not be logged',
        'input_ip_address' => '192.0.2.2',
        'input_ip_region' => Faker::Address.city,
        'input_ip_geo' => 'US',
        'input_ip_organization' => Faker::TvShows::Seinfeld.business,
        'input_ip_isp' => Faker::Internet.domain_word,
        'proxy_ip' => '192.0.2.1',
        'proxy_ip_city' => 'Example City',
        'proxy_ip_isp' => 'Example ISP',
        'proxy_type' => 'Hidden',
        'smart_learning_policy_score' => '-28',
        'true_ip' => '198.51.100.1',
        'true_ip_country' => 'United States',
        'true_ip_geo' => 'US',
        'true_ip_isp' => 'Example True ISP',
        'true_ip_organization' => 'Example Organization',
        'true_ip_region' => 'Example Region',
        'account_email_domain' => Faker::Internet.domain_name,
        'emailage.emailriskscore.fraud_type' => 'frauding',
        'emailage.emailriskscore.emailage' => '10 years',
        'emailage.emailriskscore.email_creation_days' => '1000',
        'emailage.emailriskscore.lastflaggedon' => '2020-12-01',
        'emailage.emailriskscore.source_industry' => Faker::Job.field,
      }
    end
    let(:sample_hash) do
      {
        'unknown_key' => 'dangerous data',
        'first_name' => 'unsafe first name',
        'ssn_hash' => 'unsafe ssn hash',
        'review_status' => 'safe value',
        'summary_risk_score' => 'safe value',
      }
    end

    context 'hash with mixed known and unknown keys' do
      it 'removes unknown keys and allows known keys' do
        expect(json).to eq(
          'review_status' => 'safe value',
          'summary_risk_score' => 'safe value',
        )
      end
    end

    context 'when the hash contains allowed and unallowed keys' do
      let(:redacted_response) { subject.redact(response_json) }

      it 'returns a hash with the allowed keys' do
        expect(redacted_response.keys).to contain_exactly(
          'account_email_domain',
          'agent_type',
          'device_id',
          'emailage.emailriskscore.emailage',
          'emailage.emailriskscore.email_creation_days',
          'emailage.emailriskscore.fraud_type',
          'emailage.emailriskscore.lastflaggedon',
          'emailage.emailriskscore.source_industry',
          'input_ip_geo',
          'input_ip_address',
          'input_ip_isp',
          'input_ip_organization',
          'input_ip_region',
          'proxy_ip',
          'proxy_ip_city',
          'proxy_ip_isp',
          'proxy_type',
          'smart_learning_policy_score',
          'true_ip',
          'true_ip_country',
          'true_ip_geo',
          'true_ip_isp',
          'true_ip_organization',
          'true_ip_region',
        )
      end

      it 'does not include the ThreatMetrix SmartID' do
        expect(redacted_response).not_to have_key('fuzzy_device_id')
      end
    end

    context 'nil hash argument' do
      let(:sample_hash) do
        nil
      end
      it 'produces an error about an empty body' do
        expect(json[:error]).to eq('TMx response body was empty')
      end
    end

    context 'mismatched data type argument' do
      let(:sample_hash) do
        []
      end
      it 'produces an error about malformed body' do
        expect(json[:error]).to eq('TMx response body was malformed')
      end
    end

    context 'empty hash argument' do
      let(:sample_hash) do
        {}
      end
      it 'passes the empty hash onward' do
        expect(json).to eq({})
      end
    end
  end
end
