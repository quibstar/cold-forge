defmodule ColdForgeWeb.InboundControllerTest do
  @moduledoc """
  The inbound endpoint is reachable by anyone who finds the path, so the shape
  of what it accepts and refuses matters more than most.
  """
  use ColdForgeWeb.ConnCase, async: true

  alias ColdForge.Repo
  use Oban.Testing, repo: ColdForge.Repo

  import ColdForge.OutreachFixtures

  alias ColdForge.{Inbox, Outreach}
  alias ColdForge.Workers.SendMessage

  @token "test-inbound-token"

  setup do
    project = project_fixture()
    campaign = campaign_fixture(project)
    step_fixture(campaign, %{"subject" => "Quick question", "body" => "Hi"})
    step_fixture(campaign, %{"subject" => "Re", "body" => "Bump", "delay_days" => 3})
    campaign = Outreach.get_campaign!(campaign.id)

    prospect = prospect_fixture(project, email: "sam@riveraroofing.com")
    {:ok, _} = Outreach.send_campaign(campaign, [prospect.id])
    [enrollment] = Outreach.list_enrollments(campaign.id)
    :ok = perform_job(SendMessage, %{enrollment_id: enrollment.id})
    [message] = Outreach.list_messages(project.id)

    %{project: project, prospect: prospect, message: message, enrollment: enrollment}
  end

  describe "authentication" do
    test "refuses a wrong secret", %{conn: conn} do
      conn = post(conn, ~p"/inbound/not-the-token", %{"from" => "sam@riveraroofing.com"})

      assert json_response(conn, 401) == %{"error" => "unauthorized"}
    end

    test "a wrong secret records nothing", ctx do
      post(ctx.conn, ~p"/inbound/not-the-token", %{"from" => "sam@riveraroofing.com"})

      assert Inbox.list_replies(ctx.project.id) == []
      assert Repo.reload(ctx.prospect).status == "active"
    end
  end

  describe "recording a reply" do
    test "matches on In-Reply-To and stops the campaign", ctx do
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "from" => "Sam Rivera <sam@riveraroofing.com>",
          "subject" => "Re: Quick question",
          "text" => "Yes, send it over.",
          "In-Reply-To" => "<#{ctx.message.rfc_message_id}>",
          "MessageID" => "provider-1"
        })

      assert json_response(conn, 200) == %{"status" => "recorded", "matched_by" => "exact"}
      assert Repo.reload(ctx.prospect).status == "replied"
      assert Repo.reload(ctx.enrollment).status == "stopped"
    end

    test "reads the SES/SNS shape as happily as a flat one", ctx do
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "mail" => %{
            "source" => "sam@riveraroofing.com",
            "messageId" => "ses-1",
            "commonHeaders" => %{
              "subject" => "Re: Quick question",
              "messageId" => "<CAx9@mail.gmail.com>"
            },
            "headers" => [
              %{"name" => "In-Reply-To", "value" => "<#{ctx.message.rfc_message_id}>"}
            ]
          }
        })

      assert %{"matched_by" => "exact"} = json_response(conn, 200)
      # Their own Message-ID is kept so an answer can thread under it; SES's
      # handle stays the dedupe key.
      reply = Repo.get_by!(ColdForge.Inbox.Reply, external_id: "ses-1")
      assert reply.rfc_message_id == "CAx9@mail.gmail.com"
    end

    test "reads it through the real SNS envelope", ctx do
      # What SES actually POSTs. SNS does not deliver the payload — it delivers
      # its own object with the payload as a JSON *string* under "Message".
      # Read straight off `params`, every field comes back nil and the reply is
      # silently dropped as unmatched, which is the worst possible failure:
      # replies stop being detected and the drip keeps chasing people who
      # already answered.
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "Type" => "Notification",
          "TopicArn" => "arn:aws:sns:us-east-1:123456789012:cold-forge-inbound",
          "Message" =>
            Jason.encode!(%{
              "notificationType" => "Received",
              "mail" => %{
                "source" => "sam@riveraroofing.com",
                "messageId" => "ses-sns-1",
                "commonHeaders" => %{"subject" => "Re: Quick question"},
                "headers" => [
                  %{"name" => "In-Reply-To", "value" => "<#{ctx.message.rfc_message_id}>"}
                ]
              }
            })
        })

      assert %{"matched_by" => "exact"} = json_response(conn, 200)
      assert Repo.reload(ctx.prospect).status == "replied"
    end

    test "a subscription confirmation is acknowledged, never followed", ctx do
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "Type" => "SubscriptionConfirmation",
          "SubscribeURL" => "https://sns.us-east-1.amazonaws.com/?Action=ConfirmSubscription"
        })

      assert json_response(conn, 200) == %{"status" => "confirmation_pending"}
      assert Inbox.list_replies(ctx.project.id) == []
    end

    test "mail from a stranger is accepted and ignored", ctx do
      conn = post(ctx.conn, ~p"/inbound/#{@token}", %{"from" => "nobody@elsewhere.com"})

      # A 200 so the provider stops retrying something that will never match.
      assert json_response(conn, 200) == %{"status" => "ignored"}
      assert Inbox.list_replies(ctx.project.id) == []
    end

    test "a redelivery is a no-op", ctx do
      params = %{
        "from" => "sam@riveraroofing.com",
        "In-Reply-To" => "<#{ctx.message.rfc_message_id}>",
        "MessageID" => "provider-retry"
      }

      post(ctx.conn, ~p"/inbound/#{@token}", params)
      conn = post(ctx.conn, ~p"/inbound/#{@token}", params)

      assert json_response(conn, 200) == %{"status" => "duplicate"}
      assert length(Inbox.list_replies(ctx.project.id)) == 1
    end

    test "an out-of-office is recorded without stopping anything", ctx do
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "from" => "sam@riveraroofing.com",
          "subject" => "Automatic reply: Quick question",
          "In-Reply-To" => "<#{ctx.message.rfc_message_id}>"
        })

      assert json_response(conn, 200)
      assert Repo.reload(ctx.prospect).status == "active"
      assert Repo.reload(ctx.enrollment).status == "active"
    end
  end

  describe "forwarding a copy to a real inbox" do
    alias ColdForge.Workers.ForwardReply

    @raw """
    Return-Path: <sam@riveraroofing.com>
    From: Sam Rivera <sam@riveraroofing.com>
    Subject: Re: Quick question
    MIME-Version: 1.0
    Content-Type: multipart/alternative; boundary="b1"

    --b1
    Content-Type: text/plain; charset="UTF-8"

    Yes, send me the demo link.

    --b1
    Content-Type: text/html; charset="UTF-8"

    <p>Yes, send me the demo link.</p>
    --b1--
    """

    test "a reply is stored readable and queued to forward", ctx do
      conn =
        post(ctx.conn, ~p"/inbound/#{@token}", %{
          "mail" => %{
            "source" => "sam@riveraroofing.com",
            "messageId" => "ses-fwd-1",
            "destination" => [ctx.project.from_email],
            "commonHeaders" => %{"subject" => "Re: Quick question"},
            "headers" => [
              %{"name" => "In-Reply-To", "value" => "<#{ctx.message.rfc_message_id}>"}
            ]
          },
          "content" => String.replace(@raw, "\n", "\r\n")
        })

      assert %{"matched_by" => "exact"} = json_response(conn, 200)
      assert [reply] = Inbox.list_replies(ctx.project.id)
      assert reply.body == "Yes, send me the demo link."

      assert_enqueued(
        worker: ForwardReply,
        args: %{project_id: ctx.project.id, prospect_id: ctx.prospect.id}
      )
    end

    test "mail from a stranger to a project's address is still forwarded", ctx do
      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "from" => "newperson@elsewhere.com",
        "to" => ctx.project.from_email,
        "subject" => "Saw your email"
      })

      assert_enqueued(worker: ForwardReply, args: %{project_id: ctx.project.id, prospect_id: nil})
    end

    test "mail from a stranger to a drip's own address goes to the drip's project", ctx do
      campaign_fixture(ctx.project, %{name: "New address", from_email: "kris@get.exteriorpro.io"})

      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "from" => "newperson@elsewhere.com",
        "to" => "kris@get.exteriorpro.io",
        "subject" => "Saw your email"
      })

      assert_enqueued(worker: ForwardReply, args: %{project_id: ctx.project.id, prospect_id: nil})
    end

    test "mail to an address no project sends from is not", ctx do
      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "from" => "newperson@elsewhere.com",
        "to" => "somebody@nowhere.test"
      })

      refute_enqueued(worker: ForwardReply)
    end

    test "an empty envelope sender falls back to the From header", ctx do
      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "mail" => %{
          "source" => "",
          "messageId" => "ses-null-sender",
          "destination" => [ctx.project.from_email],
          "commonHeaders" => %{
            "from" => ["New Person <newperson@elsewhere.com>"],
            "subject" => "Saw your email"
          }
        }
      })

      assert [job] = all_enqueued(worker: ForwardReply)
      assert job.args["from"] == "New Person <newperson@elsewhere.com>"
    end

    test "an autoresponse is not forwarded", ctx do
      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "mail" => %{
          "source" => "",
          "messageId" => "ses-autoresponse",
          "destination" => [ctx.project.from_email],
          "commonHeaders" => %{
            "from" => ["sam@riveraroofing.com"],
            "subject" => "(autoresponse) Quick question"
          }
        }
      })

      refute_enqueued(worker: ForwardReply)
    end

    test "an out-of-office is not forwarded", ctx do
      post(ctx.conn, ~p"/inbound/#{@token}", %{
        "from" => "sam@riveraroofing.com",
        "subject" => "Automatic reply: Quick question",
        "In-Reply-To" => "<#{ctx.message.rfc_message_id}>"
      })

      refute_enqueued(worker: ForwardReply)
    end
  end
end
