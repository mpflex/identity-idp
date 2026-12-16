require 'rails_helper'

RSpec.describe 'asset subresource integrity' do
  let(:load_path) { Rails.application.assets.resolver.resolve(logical_path) }
  let(:content) { Rails.application.assets.resolver.read(logical_path) }
  let(:link_header) { response.headers['link'] }
  let(:rendered_digest) { link_header.match(%r{<#{load_path}[^,]+integrity=([^,]+)})[1] }
  let(:expected_digest) { "sha256-#{Digest::SHA256.base64digest(content)}" }

  before { get root_url }

  ['init.js'].each do |path|
    describe path do
      let(:logical_path) { path }

      it { expect(rendered_digest).to eq(expected_digest) }

      # The legacy and NDS layouts each hard-code the integrity hash, so keep them in sync.
      it 'uses the same integrity in every layout that includes it' do
        layouts = Rails.root.glob('app/views/layouts/**/*.erb').select do |layout|
          layout.read.include?("javascript_include_tag('#{path}'")
        end
        integrities = layouts.to_h do |layout|
          [layout.relative_path_from(Rails.root).to_s, layout.read[/integrity: '([^']+)'/, 1]]
        end

        expect(layouts.size).to be >= 3
        expect(integrities.values.uniq).to eq([expected_digest]), integrities.inspect
      end
    end
  end
end
