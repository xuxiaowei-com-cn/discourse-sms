# frozen_string_literal: true

module ::DiscourseSms
  # Blocks creating chat messages and chat threads for members who still owe a
  # verified phone number.
  #
  # Why not override `Guardian#can_create_channel_message?`: chat also calls it
  # for reactions, while this setting only covers publishing new content (the
  # same scope as posts, replies, and private messages). `Chat::CreateMessage`
  # is the single entry point for normal chat messages and thread replies, and
  # `Chat::CreateThread` is the entry point for starting a thread. Both already
  # expose a `no_silenced_user` policy, and their controllers turn a failed
  # policy into HTTP 403.
  #
  # Reading, drafts, editing, and reactions stay available: an unbound member
  # can still open chat and write a draft, then bind a phone number.
  module ChatCreationExtension
    def no_silenced_user(guardian:)
      return false if DiscourseSms::PhoneVerification.required_for?(guardian.user)

      super
    end
  end
end
