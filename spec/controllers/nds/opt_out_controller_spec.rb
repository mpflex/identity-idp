require 'rails_helper'

RSpec.describe NDS::OptOutController do
  describe '#create' do
    let(:referer) { 'http://www.example.com/sign_up?source=agency' }

    before { request.env['HTTP_REFERER'] = referer }

    it 'persists the opt-out in an httponly cookie and redirects back' do
      post :create

      set_cookie = controller.send(:cookies).instance_variable_get(:@set_cookies)
      expect(set_cookie['nds_layout'][:value]).to eq('opt_out')
      expect(set_cookie['nds_layout'][:httponly]).to eq(true)
      expect(response).to redirect_to(referer)
    end

    it 'logs the opt-out event' do
      stub_analytics
      allow(controller).to receive(:nds_layout?).and_return(true)

      post :create

      expect(@analytics).to have_logged_event(
        :nds_look_and_feel_opted_out,
        previous_bucket: 'nds',
      )
    end

    it 'clears the ui_test_bucket override cookie' do
      cookies[:ui_test_bucket] = 'nds'

      post :create

      expect(response.cookies).to include('ui_test_bucket' => nil)
    end

    it 'redirects to the root path when there is no referer' do
      request.env.delete('HTTP_REFERER')

      post :create

      expect(response).to redirect_to(root_path)
    end
  end
end
