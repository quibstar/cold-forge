defmodule ColdForgeWeb.ToDo do
  @moduledoc "What's waiting on you in a project or a campaign, each a click from doing it."
  use ColdForgeWeb, :html

  attr :id, :string, required: true
  attr :base, :string, required: true, doc: "the project's or the campaign's address"
  attr :counts, :map, required: true, doc: "from `ColdForge.Markets.to_do/2`"

  def to_do(assigns) do
    ~H"""
    <ul id={@id} class="grid gap-1">
      <.item :if={@counts.replies > 0} href={@base <> "/replies"} icon="hero-inbox" urgent>
        {count(@counts.replies, "reply", "replies")} to answer
      </.item>
      <.item :if={@counts.contacts > 0} href={@base <> "/contacts"} icon="hero-star" urgent>
        {count(@counts.contacts, "contact", "contacts")} to follow up with
      </.item>
      <.item :if={@counts.calls > 0} href={@base <> "/calls"} icon="hero-phone">
        {count(@counts.calls, "person", "people")} ready to call
      </.item>
      <li
        :if={@counts.replies + @counts.contacts + @counts.calls == 0}
        class="text-sm text-base-content/60 py-1"
      >
        Nothing is waiting on you.
      </li>
    </ul>
    """
  end

  attr :href, :string, required: true
  attr :icon, :string, required: true
  attr :urgent, :boolean, default: false
  slot :inner_block, required: true

  defp item(assigns) do
    ~H"""
    <li>
      <.link
        navigate={@href}
        class={[
          "flex items-center gap-2 rounded-lg px-2 py-2 -mx-2 text-sm hover:bg-base-200",
          @urgent && "font-semibold text-primary"
        ]}
      >
        <.icon name={@icon} class="size-4 shrink-0" />
        <span class="flex-1">{render_slot(@inner_block)}</span>
        <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/40" />
      </.link>
    </li>
    """
  end

  defp count(1, one, _many), do: "1 #{one}"
  defp count(n, _one, many), do: "#{delimit(n)} #{many}"

  @doc "1216 as \"1,216\"."
  def delimit(n),
    do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")
end
