defmodule ColdForgeWeb.Router do
  use ColdForgeWeb, :router

  import ColdForgeWeb.UserAuth
  import Oban.Web.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ColdForgeWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Replies arriving from an inbound mail provider. No session and no CSRF —
  # the caller is a machine — so the secret in the path is the whole of the
  # authentication, and it is compared in constant time.
  scope "/inbound", ColdForgeWeb do
    pipe_through :api

    post "/:token", InboundController, :create
  end

  # Bounces and complaints from SES, over a different SNS topic. A separate path
  # from replies so the two topics cannot be subscribed to each other's endpoint.
  scope "/feedback", ColdForgeWeb do
    pipe_through :api

    post "/:token", FeedbackController, :create
  end

  # The endpoints that appear inside outgoing mail. Deliberately *not*
  # `:protect_from_forgery` — RFC 8058 one-click unsubscribe is POSTed by the
  # recipient's mail client, which has no CSRF token to send. Nothing here
  # touches a signed-in session, so there's no session to forge against.
  pipeline :public_tracking do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_flash
    plug :put_root_layout, html: {ColdForgeWeb.Layouts, :root}
    plug :put_secure_browser_headers
  end

  scope "/", ColdForgeWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  # Other scopes may use custom stacks.
  # scope "/api", ColdForgeWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:cold_forge, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ColdForgeWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Tracking endpoints — the URLs baked into outgoing email

  scope "/", ColdForgeWeb do
    pipe_through :public_tracking

    get "/c/:token", TrackingController, :click
    get "/o/:token", TrackingController, :open
    get "/u/:token", TrackingController, :unsubscribe_form
    post "/u/:token", TrackingController, :unsubscribe

    get "/a/:token", TrackingController, :answer_form
    post "/a/:token", TrackingController, :answer

    # A printed flyer's QR code. Public because it's scanned by strangers at a
    # supply-house counter; it counts the scan and sends them on.
    get "/f/:code", FlyerController, :scan

    # A mailed postcard's QR code: one per prospect, so a scan says who.
    get "/m/:code", PostcardController, :scan
  end

  ## Admin — the whole application. Cold Forge has exactly one operator, so the
  ## signed-in user *is* the admin; there's no second identity to model.

  # Oban's dashboard: every queue and job, with cancel, retry and delete. Its
  # own scope and live_session — the macro defines one — behind the same login,
  # checked again on the socket so a stale tab can't reconnect without it.
  scope "/admin" do
    pipe_through [:browser, :require_authenticated_user]

    oban_dashboard("/oban", on_mount: [{ColdForgeWeb.UserAuth, :require_authenticated}])
  end

  scope "/admin", ColdForgeWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :admin,
      on_mount: [
        {ColdForgeWeb.UserAuth, :require_authenticated},
        ColdForgeWeb.AdminLive.Nav
      ],
      layout: {ColdForgeWeb.Layouts, :admin} do
      live "/", AdminLive.Dashboard, :index

      live "/projects", AdminLive.Dashboard, :index
      live "/projects/new", AdminLive.Projects, :new
      live "/projects/:id/edit", AdminLive.Projects, :edit

      live "/suppressions", AdminLive.Suppressions, :index
      live "/guide", AdminLive.Guide, :index
      live "/report", AdminLive.Report, :index

      # A project's front page is its campaigns: Michigan, Grand Rapids, Dog
      # breeders, Texas. What every campaign shares — surveys, the flyer and
      # card design, call scripts — stays at the project level.
      live "/p/:project_id", AdminLive.Markets, :index
      live "/p/:project_id/c/new", AdminLive.Markets, :new
      live "/p/:project_id/c/:market_id", AdminLive.MarketShow, :show
      live "/p/:project_id/c/:market_id/edit", AdminLive.MarketShow, :edit
      live "/p/:project_id/c/:market_id/results", AdminLive.MarketShow, :results

      # The working screens exist twice: under the project (everyone in it) and
      # under one campaign (only its people). Same LiveViews and the same
      # paths after the prefix, so a link built from `@base` lands in whichever
      # one you are in. See `ColdForgeWeb.AdminLive.Nav`.
      for base <- ["/p/:project_id", "/p/:project_id/c/:market_id"] do
        live base <> "/sourcing", AdminLive.Sourcing, :index
        live base <> "/sourcing/new", AdminLive.Sourcing, :new
        live base <> "/sourcing/:id", AdminLive.Sourcing, :show
        live base <> "/sourcing/:id/edit", AdminLive.Sourcing, :edit

        live base <> "/campaigns", AdminLive.Campaigns, :index
        live base <> "/campaigns/new", AdminLive.Campaigns, :new
        live base <> "/campaigns/:id", AdminLive.CampaignShow, :show
        live base <> "/campaigns/:id/people", AdminLive.CampaignShow, :people
        live base <> "/campaigns/:id/openers", AdminLive.Openers, :index
        live base <> "/campaigns/:id/emails/new", AdminLive.CampaignShow, :new_email
        live base <> "/campaigns/:id/emails/:step_id", AdminLive.CampaignShow, :edit_email

        live base <> "/prospects", AdminLive.Prospects, :index
        live base <> "/prospects/new", AdminLive.Prospects, :new
        live base <> "/prospects/:id/edit", AdminLive.Prospects, :edit

        live base <> "/calls", AdminLive.Calls, :index
        live base <> "/calls/:id", AdminLive.CallProspect, :show

        live base <> "/postcards", AdminLive.Postcards, :index
        live base <> "/flyers", AdminLive.Flyers, :index
        live base <> "/flyers/:id/edit", AdminLive.Flyers, :edit
        live base <> "/replies", AdminLive.Replies, :index
        live base <> "/contacts", AdminLive.Contacts, :index
        live base <> "/activity", AdminLive.Messages, :index
        live base <> "/activity/:id", AdminLive.Messages, :show
      end

      live "/p/:project_id/prospects/import", AdminLive.Import, :new
      live "/p/:project_id/prospects/do-not-contact", AdminLive.DoNotContact, :index

      # Social media belongs to the whole project, not one campaign.
      live "/p/:project_id/social", AdminLive.Social, :index

      live "/p/:project_id/surveys", AdminLive.Surveys, :index
      live "/p/:project_id/surveys/new", AdminLive.Surveys, :new
      live "/p/:project_id/surveys/:id", AdminLive.SurveyShow, :show
      live "/p/:project_id/surveys/:id/edit", AdminLive.SurveyShow, :edit
      live "/p/:project_id/surveys/:id/questions/new", AdminLive.SurveyShow, :new_question

      live "/p/:project_id/surveys/:id/questions/:question_id",
           AdminLive.SurveyShow,
           :edit_question

      live "/p/:project_id/scripts", AdminLive.Scripts, :index
    end
  end

  ## Authentication routes

  scope "/", ColdForgeWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{ColdForgeWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    post "/users/update-password", UserSessionController, :update_password

    # Outside the live_session because it renders the public answer page's own
    # template, which is a plain controller view.
    get "/admin/p/:project_id/surveys/:id/preview", PreviewController, :survey

    get "/admin/p/:project_id/campaigns/:id/emails/:step_id/preview",
        PreviewController,
        :email

    # Outside the live_session: a print sheet is a standalone page with its own
    # stylesheet, Letter-sized, with none of the admin chrome.
    get "/admin/p/:project_id/flyers/print", FlyerController, :print
    get "/admin/p/:project_id/postcards/print", PostcardController, :print
    get "/admin/p/:project_id/postcards/export", PostcardController, :export
  end

  scope "/", ColdForgeWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{ColdForgeWeb.UserAuth, :mount_current_scope}] do
      # No registration route, deliberately. This is a single-operator tool on a
      # public hostname — the same one serving tracked links and unsubscribe
      # pages to strangers — so a signup form is an open door to an admin that
      # can read every prospect and send mail as the project's from-address.
      # Operator accounts are created from the console:
      #
      #     bin/cold_forge remote
      #     ColdForge.Accounts.register_user(%{email: "you@example.com"})
      #
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
