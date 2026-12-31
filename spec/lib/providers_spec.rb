require_relative "../spec_helper"
require "active_support"
require_relative "../../lib/omni_agent"

RSpec.describe OmniAgent::Providers do
  describe ".registry" do
    after { described_class.registry.delete(:custom) }

    it "keeps custom providers so agents can use them by name" do
      custom = Class.new(OmniAgent::Providers::Mock)
      described_class.registry[:custom] = custom

      expect(described_class.fetch(:custom)).to eq(custom)
      expect(Class.new(OmniAgent::Agent) { provider :custom }.new.provider).to be_a(custom)
    end
  end
end
