Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check
  get "manifest" => "rails/pwa#manifest",
    as: :pwa_manifest,
    defaults: { format: :json },
    constraints: { format: :json }
  post "/rails/active_storage/direct_uploads" => "rich_text_direct_uploads#create", as: :rich_text_direct_uploads

  # Before the events, whose public links take the whole path.
  get "admin", to: redirect("/admin/events", status: 302)

  resources :events, path: "/", only: [ :new, :create, :show ] do
    get :calendar,
      on: :member,
      defaults: { format: :ics },
      constraints: { format: :ics }

    resources :admin,
      controller: :organizer_events,
      param: :admin_token,
      only: [ :show, :edit, :update, :destroy ] do
      post :toggle_publish, on: :member

      resources :rsvps, controller: :organizer_rsvps, only: [ :update, :destroy ]
    end

    resources :rsvps, only: [ :create, :destroy ]
  end

  namespace :admin do
    resources :events, only: [ :index ] do
      member do
        post :mark_spam
        post :mark_not_spam
      end
      delete :close_session, on: :collection
    end
    resource :maintenance, only: :show, controller: :maintenance
  end

  root to: "events#new"
end
