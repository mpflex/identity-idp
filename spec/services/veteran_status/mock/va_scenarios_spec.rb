require 'rails_helper'

RSpec.describe VeteranStatus::Mock::VaScenarios do
  it 'lists the approve scenarios the mock VA page offers' do
    expect(described_class::SCENARIOS).to eq(
      %w[found no_service_history no_disability_rating disability_rating_error
         not_identifiable service_history_error status_error
         not_title_38 more_research_required not_confirmed_error missing_scope
         invalid_id_token token_error],
    )
  end

  it 'round-trips codes and tokens to scenarios' do
    described_class::SCENARIOS.each do |scenario|
      expect(described_class.scenario_for_code(described_class.code_for(scenario))).to eq(scenario)
      expect(described_class.scenario_for_token(described_class.token_for(scenario)))
        .to eq(scenario)
    end
  end

  it 'keeps codes and tokens distinct, so a code is never accepted as a token' do
    described_class::SCENARIOS.each do |scenario|
      expect(described_class.scenario_for_token(described_class.code_for(scenario))).to be_nil
      expect(described_class.scenario_for_code(described_class.token_for(scenario))).to be_nil
    end
  end

  it 'returns nil for anything else' do
    [nil, '', 'found', 'mock-code-unknown', 'mock-token-unknown', 123].each do |value|
      expect(described_class.scenario_for_code(value)).to be_nil, value.inspect
      expect(described_class.scenario_for_token(value)).to be_nil, value.inspect
    end
  end

  it 'rejects unknown scenarios when building codes and tokens' do
    expect { described_class.code_for('unknown') }.to raise_error(ArgumentError)
    expect { described_class.token_for('unknown') }.to raise_error(ArgumentError)
  end
end
