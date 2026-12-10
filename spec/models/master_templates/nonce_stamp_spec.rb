# frozen_string_literal: true

# Verifies exact nonce replacement for cached master-template HTML, including blank nonce handling.
require 'rails_helper'

RSpec.describe MasterTemplates::NonceStamp, type: :model do
  let(:nonce) { 'session-nonce-value' }
  let(:html) do
    %(<script nonce="#{nonce}"></script><script nonce="another-nonce"></script>)
  end

  it 'converts rendered HTML to a placeholder and stamps it back to the requested nonce' do
    placeholder_html = described_class.to_placeholder(html, nonce)

    expect(placeholder_html).to include(described_class::PLACEHOLDER)
    expect(placeholder_html).not_to include(nonce)
    expect(described_class.stamp(placeholder_html, nonce)).to eq(html)
  end

  it 'leaves other nonce values untouched' do
    placeholder_html = described_class.to_placeholder(html, nonce)

    expect(placeholder_html).to include('nonce="another-nonce"')
  end

  it 'leaves the HTML unchanged when the nonce is nil or blank' do
    [nil, ''].each do |blank_nonce|
      expect(described_class.to_placeholder(html, blank_nonce)).to eq(html)
      expect(described_class.stamp(described_class::PLACEHOLDER, blank_nonce)).to eq(described_class::PLACEHOLDER)
    end
  end
end
