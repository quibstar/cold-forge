defmodule ColdForge.Sending.Renderer do
  @moduledoc """
  Turns a campaign step into the exact text a prospect receives.

  Three passes, in order:

    1. **Merge tags** — `{{first_name}}`, with an optional fallback after a pipe
       (`{{first_name|there}}`) so an incomplete row degrades to "Hi there"
       rather than "Hi ".
    2. **Link rewriting** — every outbound URL in the body is replaced with a
       Cold Forge `/c/:token` redirect, which is what makes a click attributable
       to a specific send. Links already pointing at Cold Forge (the unsubscribe
       link) are left alone.
    3. **Footer** — unsubscribe link and postal address, appended unless the
       body already places `{{unsubscribe_url}}` itself.

  Bodies are authored as plain text on purpose. A cold email that arrives as a
  designed HTML template reads as bulk mail; the HTML part here is a minimal
  paragraph-wrapped version of the same words.
  """

  alias ColdForge.Outreach.{Message, Project, Prospect, CampaignStep}
  alias ColdForge.Repo
  alias ColdForge.Survey.Question
  alias ColdForge.Tracking.TrackedLink

  @tag_pattern ~r/\{\{\s*([a-zA-Z0-9_]+)\s*(?:\|([^}]*))?\}\}/

  # Tags that a later pass fills in. They have no value at merge time, and the
  # merge pass replaces anything it doesn't recognise with the empty string — so
  # without this list it deletes them before their own pass ever runs.
  @deferred_tags ~w(survey unsubscribe_url)

  @doc """
  Applies merge tags to a step's subject and body. URLs are still raw at this
  point — they can't be tokenised until the message row exists.
  """
  def render_step(
        %CampaignStep{} = step,
        %Prospect{} = prospect,
        %Project{} = project,
        campaign \\ nil
      ) do
    values = merge_values(prospect, project, campaign)

    %{
      subject: apply_tags(step.subject, values),
      body: apply_tags(step.body, values)
    }
  end

  @doc "Renders arbitrary text against a prospect — used by the step previewer."
  def preview(text, %Prospect{} = prospect, %Project{} = project, campaign \\ nil) do
    apply_tags(text, merge_values(prospect, project, campaign))
  end

  # Resolution order, most specific first:
  #
  #   1. the prospect's own column   — their industry
  #   2. their extra fields          — anything a CSV carried
  #   3. the campaign's defaults     — "everyone in this campaign is a roofer"
  #   4. the project's defaults      — true of every campaign for this idea
  #   5. whatever follows the pipe   — {{industry|contractors}}
  #
  # Most specific wins: a default is a statement about a group, a prospect's own
  # value is a fact about them, and a fact beats a generalisation.
  defp merge_values(%Prospect{} = prospect, %Project{} = project, campaign) do
    defaults =
      project
      |> defaults_of()
      |> Map.merge(defaults_of(campaign), fn _k, project_value, campaign_value ->
        presence(campaign_value) || project_value
      end)

    custom =
      prospect.custom_fields
      |> Kernel.||(%{})
      |> Map.new(fn {k, v} -> {to_string(k), v} end)

    built_in = %{
      "first_name" => prospect.first_name,
      "greeting" => greeting(prospect.first_name),
      "last_name" => prospect.last_name,
      "full_name" => Prospect.display_name(prospect),
      "email" => prospect.email,
      "company" => prospect.company,
      "title" => prospect.title,
      "industry" => prospect.industry,
      "phone" => prospect.phone,
      "website" => prospect.website,
      "sender_name" => project.from_name,
      "project" => project.name,
      # The number to ring back. A call script that says "grab me at —" with
      # nothing after it is a wasted call, which is why `Calling.Scripts`
      # refuses to render at all without one; here the fallback carries it.
      "callback" => project.phone,
      # The whole point of the redirect: authors write {{link}}, and it becomes
      # a tracked hop out to the project's landing page.
      "link" => project.landing_url
    }

    defaults
    |> Map.merge(custom, fn _k, default, own -> presence(own) || default end)
    |> Map.merge(built_in, fn _k, less_specific, own -> presence(own) || less_specific end)
  end

  # The whole opening line, or nothing. "Hi there," tells the reader it went to
  # everyone, so with no name the line is dropped (`drop_empty_tag_lines/2`) and
  # the email starts on its first sentence.
  defp greeting(first_name) do
    case presence(first_name) do
      nil -> nil
      name -> "Hi #{name},"
    end
  end

  defp defaults_of(%{merge_defaults: defaults}) when is_map(defaults) do
    Map.new(defaults, fn {k, v} -> {to_string(k), v} end)
  end

  defp defaults_of(_), do: %{}

  # A blank value must not shadow a less specific one that has something in it.
  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(value), do: value

  defp apply_tags(nil, _values), do: ""

  defp apply_tags(text, values) do
    text
    |> drop_empty_tag_lines(values)
    |> replace_tags(values)
  end

  # A tag on a line of its own — `{{opener}}` above the first paragraph — that
  # has nothing to say takes its line and the blank line after it along, so
  # the email doesn't open on an empty paragraph.
  @tag_line_pattern ~r/^[ \t]*(\{\{\s*([a-zA-Z0-9_]+)\s*(?:\|([^}]*))?\}\})[ \t]*(?:\r?\n(?:[ \t]*\r?\n)?|\z)/m

  defp drop_empty_tag_lines(text, values) do
    Regex.replace(@tag_line_pattern, text, fn line, _tag, key, fallback ->
      if key not in @deferred_tags and resolve_tag(values, key, fallback) == "",
        do: "",
        else: line
    end)
  end

  defp replace_tags(text, values) do
    Regex.replace(@tag_pattern, text, fn match, key, fallback ->
      if key in @deferred_tags do
        match
      else
        resolve_tag(values, key, fallback)
      end
    end)
  end

  defp resolve_tag(values, key, fallback) do
    case Map.get(values, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> fallback
          trimmed -> trimmed
        end

      nil ->
        fallback

      value ->
        to_string(value)
    end
  end

  @doc """
  Replaces outbound URLs in `body` with tracked redirects, inserting a
  `tracked_links` row per distinct destination.

  Returns the rewritten body. Must run after the message is inserted, since
  each link belongs to a specific message.
  """
  def rewrite_links(body, %Message{} = message, base_url) do
    body
    |> extract_urls()
    |> Enum.reject(&internal?(&1, base_url))
    |> Enum.uniq()
    # Longest first: replacing "https://site.com" before "https://site.com/demo"
    # would rewrite the prefix *inside* the longer URL and leave a mangled tail.
    |> Enum.sort_by(&String.length/1, :desc)
    |> Enum.reduce(body, fn url, acc ->
      case create_tracked_link(message, url) do
        {:ok, link} -> String.replace(acc, url, tracked_url(base_url, link.token))
        # A link we can't tokenise still has to reach the recipient — sending
        # the raw URL loses the click event, but losing the email is worse.
        {:error, _} -> acc
      end
    end)
  end

  # Trailing punctuation is almost always sentence punctuation rather than part
  # of the URL, so it's trimmed back off the match.
  defp extract_urls(body) do
    ~r/https?:\/\/[^\s<>"')\]]+/
    |> Regex.scan(body)
    |> Enum.map(fn [url] -> String.trim_trailing(url, ".") |> String.trim_trailing(",") end)
  end

  # Our own links (unsubscribe, and anything already tokenised) must not be
  # wrapped again — that would redirect Cold Forge to Cold Forge.
  defp internal?(url, base_url) do
    String.starts_with?(url, base_url)
  end

  defp create_tracked_link(message, url) do
    %TrackedLink{}
    |> TrackedLink.changeset(%{message_id: message.id, destination_url: url})
    |> Repo.insert()
  end

  defp tracked_url(base_url, token), do: "#{base_url}/c/#{token}"

  @doc """
  Appends the unsubscribe line and postal address, unless the body already
  contains an unsubscribe link.

  CAN-SPAM requires both a working opt-out and a physical address in commercial
  mail, so this is not optional decoration — it runs on every send.
  """
  def append_footer(body, %Prospect{} = prospect, %Project{} = project, base_url) do
    unsubscribe_url = unsubscribe_url(base_url, prospect)

    body =
      body
      |> append_signature(project)
      |> String.replace("{{unsubscribe_url}}", unsubscribe_url)

    if String.contains?(body, unsubscribe_url) do
      body
    else
      address = project.postal_address |> Kernel.||("") |> String.trim()
      address_line = if address == "", do: "", else: "\n#{address}"

      String.trim_trailing(body) <>
        "\n\n---\n" <>
        "Not interested? Unsubscribe here and I won't email you again: #{unsubscribe_url}" <>
        address_line
    end
  end

  def unsubscribe_url(base_url, %Prospect{} = prospect),
    do: "#{base_url}/u/#{prospect.unsubscribe_token}"

  def open_pixel_url(base_url, %Message{} = message),
    do: "#{base_url}/o/#{message.open_token}.png"

  @doc """
  Replaces `{{survey}}` with the campaign's first question and, where the kind
  allows it, a one-click link per answer.

  The links only *propose* an answer — `/a/:token` lands on a page that
  pre-selects it and asks the person to confirm. A link that committed on being
  fetched would be answered by every mail scanner that checks the URL.
  """
  def render_survey(body, %Message{} = message, question, prospect, base_url) do
    cond do
      not String.contains?(body, "{{survey}}") ->
        body

      is_nil(question) ->
        # The tag is in the body but the campaign has no survey. Leaving
        # "{{survey}}" in an email is worse than leaving a gap.
        String.replace(body, "{{survey}}", "")

      true ->
        String.replace(body, "{{survey}}", question_block(message, question, prospect, base_url))
    end
  end

  # `clickable_answers/1` decides what can be a one-click link: a pick-one or a
  # numeric scale, but never a pick-any — one click can't express "these three",
  # and recording it as if it could would corrupt the result.
  defp question_block(message, question, prospect, base_url) do
    case Question.clickable_answers(question) do
      [] ->
        {:ok, link} = ColdForge.Survey.build_open_link(message, question, prospect)
        "#{question.prompt}\n\n  #{base_url}/a/#{link.token}"

      answers ->
        links =
          message
          |> ColdForge.Survey.build_answer_links(question, prospect, answers)
          |> Enum.map_join("\n", fn {answer, token} -> "  #{answer}: #{base_url}/a/#{token}" end)

        "#{question.prompt}\n\n#{links}"
    end
  end

  @doc """
  The project's sign-off, added unless the body already ends with one.

  This is the branding that belongs in cold mail: a person's name and details,
  not a letterhead. Skipped when the author has clearly written their own —
  a doubled signature reads worse than none.
  """
  def append_signature(body, %Project{signature: signature}) when signature in [nil, ""],
    do: body

  def append_signature(body, %Project{signature: signature}) do
    trimmed = String.trim(signature)

    if String.contains?(body, trimmed) do
      body
    else
      String.trim_trailing(body) <> "\n\n" <> trimmed
    end
  end

  @doc """
  Everything a message will look like, without writing anything to the database.

  Used by the preview pane and the test send.

  Links keep their real destination rather than becoming tracked `/c/` links.
  A real tracked link would mean a `tracked_links` row per keystroke and a click
  count polluted by your own previews; a fake one (`/c/preview0`, as this used
  to produce) resolves to nothing, so the one link you most want to check — the
  call to action — was dead in both the preview and the test email. Showing the
  destination is the useful version anyway: it answers "where does this go?"
  """
  def preview_message(subject, body, %Prospect{} = prospect, %Project{} = project, opts \\ []) do
    base_url = opts[:base_url] || ColdForge.Sending.base_url(project)
    branded? = Keyword.get(opts, :branded, false)
    question = opts[:question]
    campaign = opts[:campaign]
    values = merge_values(prospect, project, campaign)

    subject = apply_tags(subject, values)

    text =
      body
      |> apply_tags(values)
      |> preview_survey(question, base_url)
      |> append_footer(prospect, project, base_url)

    %{
      subject: subject,
      text: text,
      html: html_body(text, preview_pixel(base_url), project, branded?, base_url)
    }
  end

  # Mirrors render_survey/5 minus the inserts: a real answer link per keystroke
  # would leave a trail of dead rows and a survey that looks answered.
  defp preview_survey(body, nil, _base_url), do: String.replace(body, "{{survey}}", "")

  defp preview_survey(body, question, base_url) do
    block =
      case Question.clickable_answers(question) do
        [] ->
          "#{question.prompt}\n\n  #{base_url}/a/preview"

        answers ->
          links =
            answers
            |> Enum.with_index()
            |> Enum.map_join("\n", fn {answer, i} -> "  #{answer}: #{base_url}/a/preview#{i}" end)

          "#{question.prompt}\n\n#{links}"
      end

    String.replace(body, "{{survey}}", block)
  end

  defp preview_pixel(base_url), do: "#{base_url}/o/preview.png"

  @doc """
  A minimal HTML part: paragraphs, linkified URLs, and the open pixel.

  Plain by default. The plain-text part is the real message, and an HTML
  template around a cold email is the clearest signal that it was sent in bulk.
  `branded: true` opts into the wrapper for blasts, where the recipient already
  knows who you are.
  """
  def to_html(text, %Message{} = message, base_url, project \\ nil, branded? \\ false) do
    html_body(text, open_pixel_url(base_url, message), project, branded?, base_url)
  end

  defp html_body(text, pixel_url, project, branded?, base_url) do
    paragraphs =
      text
      |> String.split(~r/\n{2,}/)
      |> Enum.map_join("\n", fn para ->
        para
        |> escape()
        |> linkify()
        |> String.replace("\n", "<br>\n")
        |> then(&"<p>#{&1}</p>")
      end)

    pixel = ~s(<img src="#{pixel_url}" width="1" height="1" alt="">)

    if branded? and project do
      branded_html(paragraphs, pixel, project, base_url)
    else
      plain_html(paragraphs, pixel)
    end
  end

  defp plain_html(paragraphs, pixel) do
    """
    <div style="font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;font-size:15px;line-height:1.5;color:#111">
    #{paragraphs}
    </div>
    #{pixel}
    """
  end

  # Modelled on the ExteriorPro transactional template, including the two
  # decisions its own comments argue for: a white header rather than a coloured
  # band, because the logo carries the brand and a band fights it; and the logo
  # *above* the name rather than instead of it, because a mark on its own asks
  # the reader to recognise it.
  #
  # Styles are inline and the layout is a plain centered block because mail
  # clients are not browsers — Outlook drops most of a stylesheet, and there is
  # no flexbox to rely on. PNG or JPG only: Gmail and Outlook won't render SVG.
  defp branded_html(paragraphs, pixel, %Project{} = project, base_url) do
    accent = project.brand_color || "#0f766e"
    logo = Project.logo_src(project, base_url)

    logo_img =
      if logo do
        ~s(<img src="#{logo}" alt="#{escape(project.name)}" style="display:block;margin:0 auto 10px;max-height:56px;max-width:200px">)
      else
        ""
      end

    """
    <div style="background-color:#e8e8ea;padding:32px 16px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;line-height:1.6;color:#1a1a1a">
      <div style="max-width:600px;margin:0 auto;background-color:#ffffff;border-radius:12px;overflow:hidden">
        <div style="padding:40px 32px 0;text-align:center">
          #{logo_img}
          <p style="margin:0;font-size:20px;font-weight:700;letter-spacing:-0.3px;color:#{accent}">#{escape(project.name)}</p>
        </div>
        <div style="padding:24px 32px 32px;color:#333333;font-size:15px;line-height:1.7">
          #{paragraphs}
        </div>
        <div style="background-color:#fafafb;padding:24px 32px;text-align:center;font-size:12px;color:#888888;border-top:1px solid #ececef">
          <p style="margin:4px 0"><strong>#{escape(project.name)}</strong></p>
        </div>
      </div>
    </div>
    #{pixel}
    """
  end

  # Escaping happens before linkifying so a URL's own characters survive, but
  # any angle brackets the author typed can't inject markup.
  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp linkify(text) do
    Regex.replace(~r/https?:\/\/[^\s<>"')\]]+/, text, fn url ->
      ~s(<a href="#{url}">#{url}</a>)
    end)
  end
end
