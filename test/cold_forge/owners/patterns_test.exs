defmodule ColdForge.Owners.PatternsTest do
  use ExUnit.Case, async: true

  alias ColdForge.Owners.Patterns

  defp name(text) do
    case Patterns.find(text) do
      %{first_name: first, last_name: last, title: title} -> {first, last, title}
      nil -> nil
    end
  end

  test "a name with its title after it" do
    assert name("Meet the team\nJohn Smith, Owner\nJohn has 20 years on roofs.") ==
             {"John", "Smith", "Owner"}

    assert name("Dave O'Brien\nFounder & CEO") == {"Dave", "O'Brien", "Founder & CEO"}
    assert name("Hi, I'm Maria Lopez, the owner of Lopez Gutters.") == {"Maria", "Lopez", "Owner"}
  end

  test "a title with the name after it" do
    assert name("Owner: Tom McAllister") == {"Tom", "McAllister", "Owner"}
    assert name("President\nKaren J. Wells") == {"Karen", "Wells", "President"}
  end

  test "founded by and owned and operated by" do
    assert name("Founded in 1998 by Rick Hansen, we've roofed West Michigan for years.") ==
             {"Rick", "Hansen", "Owner"}

    assert name("Owned and operated by Mike and Lisa Brandt since 2004.") ==
             {"Mike", "Brandt", "Owner"}
  end

  test "words shaped like a name are not a name" do
    assert name("Owner Operated Business. Free Estimates.") == nil
    assert name("President Roofing, Owner") == nil
    assert name("Family Owned, Owner Operated") == nil
  end

  test "a credit or a phrase shaped like a name is not a name" do
    assert name("Website by\nSites Direct\nOwner Login") == nil
    assert name("Quality you expect from a standard Amish-led, owner operated crew.") == nil
    assert name("Standard Amish-led, owner") == nil
  end

  test "a reviewer who owns a property, and a vice president, aren't the owner" do
    assert name("\"They replaced every window in a day.\"\nSarah T. Property Owner") == nil
    assert name("Jake Vice President") == nil
  end

  test "a co- title is not a last name" do
    assert name("Kris Co-Founder & CEO") == nil
    assert name("Mike Dias-Co-Founder") == nil
    assert name("Matt Jones, Co-Founder") == {"Matt", "Jones", "Co-founder"}
  end

  test "an uncommon first name is left for Claude" do
    assert name("Tren Hundley\nOwner") == nil
    assert name("Dave Kowalski-Brown\nOwner") == {"Dave", "Kowalski-Brown", "Owner"}
  end

  test "a customer in a testimonial is not the owner" do
    assert name("\"Great job on our roof!\" - Home Owner Mike Johnson") == nil
    assert name("Mike did a great job. Sarah Peters, Grand Rapids") == nil
  end

  test "the quote is the words matched, line breaks collapsed" do
    assert %{quote: "John Smith Owner"} = Patterns.find("John Smith\nOwner")
  end

  test "nothing to find" do
    assert Patterns.find("We do roofs. Call today.") == nil
    assert Patterns.find(nil) == nil
  end
end
