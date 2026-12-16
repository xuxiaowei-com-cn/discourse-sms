# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebHookUserSerializer do
  fab!(:user)
  fab!(:admin)

  let(:serializer) { WebHookUserSerializer.new(user, scope: Guardian.new(admin), root: false) }

  before do
    SiteSetting.sms_enabled = true
    SiteSetting.sms_webhook_include_phone_number = false
  end

  def bind_phone
    DiscourseSms::PhoneBinding.create!(
      user: user,
      phone_number: "+8613800138000",
      verified_at: Time.zone.now,
    )
  end

  it "includes the masked phone and verification time after the member binds" do
    bind_phone

    payload = serializer.as_json
    expect(payload[:sms_phone_masked]).to eq("+8613******00")
    expect(payload[:sms_phone_verified_at]).to be_present
    expect(payload).not_to have_key(:sms_phone_number)
  end

  it "includes the full phone number when the setting is enabled" do
    SiteSetting.sms_webhook_include_phone_number = true
    bind_phone

    expect(serializer.as_json[:sms_phone_number]).to eq("+8613800138000")
  end

  it "returns nil phone fields when the member has no binding" do
    payload = serializer.as_json
    expect(payload[:sms_phone_masked]).to be_nil
    expect(payload[:sms_phone_verified_at]).to be_nil
  end
end
