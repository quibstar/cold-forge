defmodule ColdForge.Owners.Patterns do
  @moduledoc """
  Finds an owner's name in a website's text without asking anyone: the free
  first try before `ColdForge.Owners.Claude`.

  Only a name the site *labels* as the owner counts — "John Smith, Owner",
  "Owner: John Smith", "founded by John Smith", "owned and operated by John
  and Mary Smith". A bare name is never enough: contractor sites are full of
  them in testimonials ("Mike did a great job"), and a cold email that greets
  a happy customer by name is worse than "Hi there".

  Pure: text in, a name or nil out. The text keeps the page's line breaks
  (one line per element), because a name in a heading with the title in the
  line under it is the commonest layout on an about page.
  """

  alias ColdForge.Owners.FirstNames

  # Roles that mean the person owns or runs the business. A general manager
  # or an estimator doesn't decide on software, so they aren't here.
  @title ~S"(?i:(?:co-?)?owner|(?:co-?)?founder|president|ceo|c\.e\.o\.|proprietor)"
  @title_extra ~S"(?i:(?:co-?)?owner|(?:co-?)?founder|president|ceo|operator|lead estimator|general manager)"
  @titles "#{@title}(?:\\s*(?:&|and|/|,)\\s*#{@title_extra})*"

  # First name, an optional middle initial, last name. Capitalised the way a
  # site writes a person's name; "JOHN SMITH" in a shouty heading is missed,
  # which is the safe way to be wrong.
  # A hyphen joins two capitalised names ("Kowalski-Brown"), never a word
  # ("Amish-led").
  @word ~S"[A-Z][a-z]+(?:-[A-Z][a-z]+|'[A-Z]?[a-z]+)?"
  @last ~S"(?:Mc|Mac|O'|De|Van )?[A-Z][a-z]+(?:-[A-Z][a-z]+|'[A-Z]?[a-z]+)?"
  @name "(#{@word})(?:\\s+[A-Z]\\.?)?\\s+(#{@last})"

  # Between a name and its title: a comma, a dash, a bar, a colon, a slash, an
  # opening bracket, or just the line break between two elements.
  @sep ~S"[ \t]*(?:,|–|—|-|\||:|/|\()?\s*(?:(?i:the|our|proud)\s+)*"

  @patterns [
    # "John Smith, Owner" / "John Smith\nFounder & CEO" / "I'm John Smith, the owner"
    {:name_title, Regex.compile!("#{@name}#{@sep}(#{@titles})\\b")},
    # "Owner: John Smith" / "Owner\nJohn Smith" / "Founder & President John Smith"
    # Not "Home Owner Mike Johnson", which is a testimonial.
    {:title_name,
     Regex.compile!(
       "(?<!(?i:home|business|property|pet|dog|cat|happy) )\\b(#{@titles})[ \\t]*[:\\-–—|,]?\\s*(?:(?i:is)\\s+)?#{@name}"
     )},
    # "owned and operated by John and Mary Smith"
    {:by_couple,
     Regex.compile!(
       "(?i:founded|started|owned(?:\\s+and\\s+operated)?|run|operated)\\s+by\\s+(?:(?i:owners?)\\s+)?(#{@word})\\s+(?:and|&)\\s+#{@word}\\s+(#{@last})"
     )},
    # "founded by John Smith" / "owned and operated by John Smith"
    {:by_name,
     Regex.compile!(
       "(?i:founded|started|owned(?:\\s+and\\s+operated)?|run|operated)\\s+(?:in\\s+\\d{4}\\s+)?by\\s+(?:(?i:owner)\\s+)?#{@name}"
     )}
  ]

  # Words that fit the shape of a name but aren't one. "Owner Operated
  # Business", "President Roofing", "Free Estimates" and the like.
  @not_names ~w(
    roofing roof roofs roofers roofer siding gutter gutters window windows door doors
    exterior exteriors construction contracting contractor contractors builders building
    home homes house improvement improvements remodeling remodel restoration repair repairs
    company inc llc corp services service solutions group team staff crew our the about
    meet contact free estimate estimates call today now operated owned family local business
    owner owners founder founders president ceo general manager office sales customer
    customers quality best your and of in for since years year north south east west
    american united national county city state storm damage insurance licensed insured
    certified veteran christian award winning trusted professional professionals premier
    elite pro pros mr mrs ms dr view more read learn project projects gallery reviews review
    privacy policy terms copyright rights reserved services residential commercial metal
    shingle shingles tile vinyl seamless replacement installation energy star new old
    christmas lights texas florida michigan sites site direct standard web design designs
    media marketing digital powered amish led vice assistant executive property properties
    co
  )

  @doc """
  `%{first_name:, last_name:, title:, quote:}` for the first owner the text
  names, or nil.

  `quote` is the words matched, exactly as they appear in the text (line
  breaks collapsed), so the name can be traced to its page.
  """
  @spec find(String.t()) :: map() | nil
  def find(text) when is_binary(text) do
    Enum.find_value(@patterns, fn {kind, re} ->
      re
      |> Regex.scan(text, return: :index)
      |> Enum.find_value(&to_owner(kind, &1, text))
    end)
  end

  def find(_), do: nil

  defp to_owner(kind, [{start, len} | groups], text) do
    parts = Enum.map(groups, fn {s, l} -> if s >= 0, do: binary_part(text, s, l), else: nil end)
    quote = text |> binary_part(start, len) |> collapse()

    {first, last, title} =
      case {kind, parts} do
        {:name_title, [first, last, title | _]} -> {first, last, title}
        {:title_name, [title, first, last | _]} -> {first, last, title}
        {:by_couple, [first, last | _]} -> {first, last, "Owner"}
        {:by_name, [first, last | _]} -> {first, last, "Owner"}
      end

    last = String.trim(last)

    if name?(first, last) do
      %{first_name: first, last_name: last, title: tidy_title(title), quote: quote}
    end
  end

  # A common first name, and nothing in it that's a word on a contractor's
  # site. An uncommon first name isn't wrong, but it's left to Claude, which
  # reads the sentence around it (`ColdForge.Owners.FirstNames`).
  defp name?(first, last) do
    words = [first | String.split(last, ~r/[\s\-']/, trim: true)]

    first != last and FirstNames.common?(first) and
      not Enum.any?(words, &(String.downcase(&1) in @not_names))
  end

  defp tidy_title(title) do
    title
    |> collapse()
    |> String.split(" ")
    |> Enum.map_join(" ", fn word ->
      if String.downcase(word) in ["ceo", "c.e.o."], do: "CEO", else: String.capitalize(word)
    end)
  end

  defp collapse(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()
end
