# frozen_string_literal: true

class CheckPaymentAddressWorker
  include Sidekiq::Job
  sidekiq_options retry: 0, queue: :default

  def perform(user_id)
    user = User.find_by(id: user_id)
    return unless user

    fraud_match = payment_address_matches_fraud_account?(user) ||
                  stripe_fingerprint_matches_fraud_account?(user)

    if fraud_match && user.can_flag_for_fraud?
      user.flag_for_fraud!(author_name: "CheckPaymentAddress")
      return
    end

    tos_match = payment_address_matches_tos_account?(user) ||
                stripe_fingerprint_matches_tos_account?(user)

    if tos_match && !user.suspended?
      user.put_on_probation(
        author_name: "CheckPaymentAddress",
        content: "Probated (payouts suspended) automatically on #{Time.current.to_fs(:formatted_date_full_month)} because of shared payout address with a TOS-suspended account"
      )
    end
  end

  private
    def payment_address_matches_fraud_account?(user)
      return false if user.payment_address.blank?

      blocked_email = BlockedObject.find_active_object(user.payment_address)
      return true if blocked_email.present?

      User.where(
        payment_address: user.payment_address,
        user_risk_state: "suspended_for_fraud"
      ).where.not(id: user.id).exists?
    end

    def payment_address_matches_tos_account?(user)
      return false if user.payment_address.blank?

      User.where(
        payment_address: user.payment_address,
        user_risk_state: "suspended_for_tos_violation"
      ).where.not(id: user.id).exists?
    end

    def stripe_fingerprint_matches_fraud_account?(user)
      fingerprints = user.alive_bank_accounts.where.not(stripe_fingerprint: [nil, ""]).distinct.pluck(:stripe_fingerprint)
      return false if fingerprints.empty?

      return true if BlockedObject.find_active_objects(fingerprints).present?

      BankAccount
        .joins(:user)
        .where(stripe_fingerprint: fingerprints)
        .where.not(user_id: user.id)
        .where(users: { user_risk_state: "suspended_for_fraud" })
        .exists?
    end

    def stripe_fingerprint_matches_tos_account?(user)
      fingerprints = user.alive_bank_accounts.where.not(stripe_fingerprint: [nil, ""]).distinct.pluck(:stripe_fingerprint)
      return false if fingerprints.empty?

      BankAccount
        .joins(:user)
        .where(stripe_fingerprint: fingerprints)
        .where.not(user_id: user.id)
        .where(users: { user_risk_state: "suspended_for_tos_violation" })
        .exists?
    end
end
