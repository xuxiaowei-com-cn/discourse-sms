# frozen_string_literal: true

require "rails_helper"

RSpec.describe DiscourseSms::DebugVerification do
  fab!(:user)

  let(:phone) { "+8613800138000" }
  let(:redis_key) { described_class.redis_key(phone) }

  before do
    SiteSetting.sms_enabled = true
    SiteSetting.sms_default_country_code = "86"
    SiteSetting.sms_debug_usernames = ""
    SiteSetting.sms_debug_phone_numbers = ""
  end

  after { Discourse.redis.del(redis_key) }

  describe ".target?" do
    it "does not match when no debug target is configured" do
      expect(described_class.target?(phone: phone, user: user)).to eq(false)
    end

    it "matches a configured username case-insensitively" do
      SiteSetting.sms_debug_usernames = "someone|#{user.username.upcase}"

      expect(described_class.target?(phone: "+8613900139000", user: user)).to eq(true)
    end

    it "matches a configured phone number using the default country code" do
      SiteSetting.sms_debug_phone_numbers = "13800138000"

      expect(described_class.target?(phone: phone)).to eq(true)
    end

    it "matches a configured E.164 phone number" do
      SiteSetting.sms_debug_phone_numbers = phone

      expect(described_class.target?(phone: phone)).to eq(true)
    end

    it "does not match unrelated usernames or phone numbers" do
      SiteSetting.sms_debug_usernames = "someone-else"
      SiteSetting.sms_debug_phone_numbers = "+8613900139000"

      expect(described_class.target?(phone: phone, user: user)).to eq(false)
    end

    it "is disabled when the plugin is disabled" do
      SiteSetting.sms_enabled = false
      SiteSetting.sms_debug_phone_numbers = phone

      expect(described_class.target?(phone: phone)).to eq(false)
    end
  end

  describe ".issue_code" do
    it "stores a six digit code in Redis and writes it to the log" do
      allow(Rails.logger).to receive(:warn)

      described_class.issue_code(phone: phone, user: user, ttl: 10.minutes)

      expect(Rails.logger).to have_received(:warn).with(
        /debug SMS code for #{Regexp.escape(phone)} \(user #{user.username}\): \d{6}/,
      )

      expect(Discourse.redis.get(redis_key)).to match(/\A\d{6}\z/)
      expect(Discourse.redis.ttl(redis_key)).to be_within(5).of(600)
    end

    it "labels registration codes" do
      allow(Rails.logger).to receive(:warn)

      described_class.issue_code(phone: phone, user: nil, ttl: 10.minutes)

      expect(Rails.logger).to have_received(:warn).with(/\(registration\): \d{6}/)
    end
  end

  describe ".verify_code" do
    before { described_class.issue_code(phone: phone, user: user, ttl: 10.minutes) }

    it "accepts the stored code once and removes it from Redis" do
      code = Discourse.redis.get(redis_key)

      expect(described_class.verify_code(phone: phone, code: code)).to eq(true)
      expect(Discourse.redis.get(redis_key)).to be_nil
      expect(described_class.verify_code(phone: phone, code: code)).to eq(false)
    end

    it "rejects an incorrect code" do
      code = Discourse.redis.get(redis_key)
      wrong = code == "000000" ? "111111" : "000000"

      expect(described_class.verify_code(phone: phone, code: wrong)).to eq(false)
      expect(Discourse.redis.get(redis_key)).to eq(code)
    end

    it "rejects verification when no code was issued" do
      Discourse.redis.del(redis_key)

      expect(described_class.verify_code(phone: phone, code: "123456")).to eq(false)
    end
  end
end
