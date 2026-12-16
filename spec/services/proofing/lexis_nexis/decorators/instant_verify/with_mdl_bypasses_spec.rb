require 'rails_helper'

RSpec.describe Proofing::LexisNexis::Decorators::InstantVerify::WithMdlBypasses do
  let(:proofer) { instance_double(Proofing::LexisNexis::Ddp::Proofers::InstantVerifyProofer) }
  subject { described_class.new(proofer) }

  before do
    allow(IdentityConfig.store).to receive(:idv_lexis_nexis_instant_verify_mdl_bypass_error_codes)
      .and_return({
        'IdentityOccupancyVerified' => ['occupancy_not_verified_fail'],
        'DriversLicense' => ['unable_to_find_dl_fail'],
      })
  end

  describe '#proof' do
    let(:applicant) { { first_name: 'Testing', last_name: 'Testington' } }
    let(:error_code_items) { [] }
    let(:errors) do
      {
        InstantVerify: [{
          'Items' => error_code_items,
        }],
      }
    end
    let(:success) { false }
    let(:original_result) do
      Proofing::Resolution::Result.new(
        success:,
        errors:,
        exception: nil,
        vendor_name: 'lexisnexis:InstantVerify',
        vendor_id: 'vendor_id',
        transaction_id: 'abc123',
        request_id: 'request-123',
        response_description: 'Required combination of checks not passed',
        customer_user_id: Faker::Internet.uuid,
        verified_attributes: ['name'],
        reference: Faker::Internet.uuid,
        reason_codes: ['codes'],
        source_attribution: ['attributes'],
        vendor_workflow: 'workflow',
        failed_result_can_pass_with_additional_verification: true,
        attributes_requiring_additional_verification: [:address],
        bypassed_reason_codes: [{ name: 'PreviousBypasses', reason: 'Testing' }],
      )
    end

    before do
      allow(proofer).to receive(:proof).and_return(original_result)
    end

    context 'when the original result is successful' do
      let(:success) { true }

      it 'returns the original result object' do
        expect(subject.proof(applicant)).to be(original_result)
      end
    end

    context 'when the original result is unsuccessful' do
      context 'when the result contains only bypassable failures' do
        context 'when the failure is an "occupancy_not_verified_fail" code' do
          let(:error_code_items) do
            [
              {
                'ItemName' => 'IdentityOccupancyVerified',
                'ItemStatus' => 'fail',
                'ItemReason' => {
                  'Code' => 'occupancy_not_verified_fail',
                },
              },
              {
                'ItemName' => 'OtherCheck',
                'ItemStatus' => 'pass',
              },
            ]
          end

          it 'returns a successful result object' do
            expect(subject.proof(applicant)).to have_attributes(
              success: true,
              errors: original_result.errors,
              exception: original_result.exception,
              vendor_name: original_result.vendor_name,
              vendor_id: original_result.vendor_id,
              transaction_id: original_result.transaction_id,
              request_id: original_result.request_id,
              response_description: original_result.response_description,
              customer_user_id: original_result.customer_user_id,
              verified_attributes: original_result.verified_attributes,
              reference: original_result.reference,
              reason_codes: original_result.reason_codes,
              source_attribution: original_result.source_attribution,
              vendor_workflow: original_result.vendor_workflow,
              failed_result_can_pass_with_additional_verification:
                original_result.failed_result_can_pass_with_additional_verification,
              attributes_requiring_additional_verification:
                original_result.attributes_requiring_additional_verification,
              bypassed_reason_codes: contain_exactly(
                *original_result.bypassed_reason_codes,
                {
                  name: 'id_resolution_check_bypassed',
                  reason: 'mdl',
                  bypassed_checks: [{ IdentityOccupancyVerified: 'occupancy_not_verified_fail' }],
                },
              ),
            )
          end
        end

        context 'when the failure is an "unable_to_find_dl_fail" code' do
          let(:error_code_items) do
            [
              {
                'ItemName' => 'DriversLicense',
                'ItemStatus' => 'not_passing',
                'ItemReason' => {
                  'Code' => 'unable_to_find_dl_fail',
                },
              },
              {
                'ItemName' => 'OtherCheck',
                'ItemStatus' => 'pass',
              },
            ]
          end

          it 'returns a successful result object' do
            expect(subject.proof(applicant)).to have_attributes(
              success: true,
              errors: original_result.errors,
              exception: original_result.exception,
              vendor_name: original_result.vendor_name,
              vendor_id: original_result.vendor_id,
              transaction_id: original_result.transaction_id,
              request_id: original_result.request_id,
              response_description: original_result.response_description,
              customer_user_id: original_result.customer_user_id,
              verified_attributes: original_result.verified_attributes,
              reference: original_result.reference,
              reason_codes: original_result.reason_codes,
              source_attribution: original_result.source_attribution,
              vendor_workflow: original_result.vendor_workflow,
              failed_result_can_pass_with_additional_verification:
                original_result.failed_result_can_pass_with_additional_verification,
              attributes_requiring_additional_verification:
                original_result.attributes_requiring_additional_verification,
              bypassed_reason_codes: contain_exactly(
                *original_result.bypassed_reason_codes,
                {
                  name: 'id_resolution_check_bypassed',
                  reason: 'mdl',
                  bypassed_checks: [{ DriversLicense: 'unable_to_find_dl_fail' }],
                },
              ),
            )
          end
        end

        context 'when multiple bypassable failures exist' do
          let(:error_code_items) do
            [
              {
                'ItemName' => 'DriversLicense',
                'ItemStatus' => 'fail',
                'ItemReason' => {
                  'Code' => 'unable_to_find_dl_fail',
                },
              },
              {
                'ItemName' => 'IdentityOccupancyVerified',
                'ItemStatus' => 'fail',
                'ItemReason' => {
                  'Code' => 'occupancy_not_verified_fail',
                },
              },
              {
                'ItemName' => 'OtherCheck',
                'ItemStatus' => 'pass',
              },
            ]
          end

          it 'returns a successful result object' do
            expect(subject.proof(applicant)).to have_attributes(
              success: true,
              errors: original_result.errors,
              exception: original_result.exception,
              vendor_name: original_result.vendor_name,
              vendor_id: original_result.vendor_id,
              transaction_id: original_result.transaction_id,
              request_id: original_result.request_id,
              response_description: original_result.response_description,
              customer_user_id: original_result.customer_user_id,
              verified_attributes: original_result.verified_attributes,
              reference: original_result.reference,
              reason_codes: original_result.reason_codes,
              source_attribution: original_result.source_attribution,
              vendor_workflow: original_result.vendor_workflow,
              failed_result_can_pass_with_additional_verification:
                original_result.failed_result_can_pass_with_additional_verification,
              attributes_requiring_additional_verification:
                original_result.attributes_requiring_additional_verification,
              bypassed_reason_codes: contain_exactly(
                *original_result.bypassed_reason_codes,
                {
                  name: 'id_resolution_check_bypassed',
                  reason: 'mdl',
                  bypassed_checks: contain_exactly(
                    { IdentityOccupancyVerified: 'occupancy_not_verified_fail' },
                    { DriversLicense: 'unable_to_find_dl_fail' },
                  ),
                },
              ),
            )
          end
        end
      end

      context 'when the result contains additional failures' do
        let(:error_code_items) do
          [
            {
              'ItemName' => 'IdentityOccupancyVerified',
              'ItemStatus' => 'fail',
              'ItemReason' => {
                'Code' => 'occupancy_not_verified_fail',
              },
            },
            {
              'ItemName' => 'IAmError',
              'ItemStatus' => 'fail',
              'ItemReason' => {
                'Code' => 'i_am_error',
              },
            },
          ]
        end

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when no bypassed errors are present' do
        let(:error_code_items) do
          [
            {
              'ItemName' => 'IAmError',
              'ItemStatus' => 'fail',
              'ItemReason' => {
                'Code' => 'i_am_error',
              },
            },
            {
              'ItemName' => 'DateOfBirth',
              'ItemStatus' => 'fail',
              'ItemReason' => {
                'Code' => 'does_not_match',
              },
            },
          ]
        end

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when the error code items are not failures' do
        let(:error_code_items) do
          [
            {
              'ItemName' => 'IdentityOccupancyVerified',
              'ItemStatus' => 'failed',
            },
            {
              'ItemName' => 'IAmError',
              'ItemStatus' => 'failed',
            },
          ]
        end

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when mdl bypass config is empty' do
        let(:error_codes_items) do
          [
            {
              'ItemName' => 'IdentityOccupancyVerified',
              'ItemStatus' => 'failed',
            },
          ]
        end

        before do
          allow(IdentityConfig.store)
            .to receive(:idv_lexis_nexis_instant_verify_mdl_bypass_error_codes).and_return({})
        end

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when the error code items are nil' do
        let(:error_code_items) { nil }

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when the errors is an empty hash' do
        let(:errors) { {} }

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end

      context 'when the original result contains an exception' do
        let(:original_result) do
          Proofing::Resolution::Result.new(
            success:,
            errors:,
            exception: 'I_AM_ERROR',
            vendor_name: 'lexisnexis:InstantVerify',
            transaction_id: 'abc123',
            failed_result_can_pass_with_additional_verification: true,
            attributes_requiring_additional_verification: [:address],
            bypassed_reason_codes: [{ name: 'PreviousBypasses', reason: 'Testing' }],
          )
        end

        it 'returns the original result object' do
          expect(subject.proof(applicant)).to be(original_result)
        end
      end
    end
  end
end
