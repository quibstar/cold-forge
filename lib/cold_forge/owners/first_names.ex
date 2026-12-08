defmodule ColdForge.Owners.FirstNames do
  @moduledoc """
  Common first names, so a pattern match is only trusted when it starts with
  one.

  The patterns match the *shape* of a name next to "Owner", and a site is full
  of capitalised pairs that aren't people: "Sites Direct Owner" in a footer
  credit, "Standard Amish-led, owner" in a sentence. Those greet the owner as
  "Hi Sites". A first name that isn't on this list isn't thrown away; the
  site goes to Claude instead, which reads the sentence around it.

  Not meant to be complete: a missing name costs one Claude call, not a
  wrong greeting.
  """

  @names ~w(
    aaron abby abe abel abigail adam adrian adriana aiden al alan albert alberto alex alexa
    alexander alexis alfred alfredo ali alice alicia allen allison alma alvin amanda amber amy
    ana andre andrea andres andrew andy angel angela angie anita ann anna anne annie anthony
    antonio april archie arlene armando arnold art arthur ashley audrey austin barb barbara
    barry bart becky ben benjamin bernard bert beth betty beverly bill billy blake bob bobby
    bonnie brad bradley brady brandon brandy brenda brent brett brian bridget brittany brooke
    bruce bryan bryce bud buddy byron caleb calvin cameron carl carla carlos carmen carol
    carolyn carrie carson casey cassie catherine cathy cecil chad charles charlene charlie
    chase cheryl chester chris christian christina christine christopher chuck cindy clara
    clarence clark claude clay clayton clifford clint clinton cody cole colin colleen connie
    connor corey cory courtney craig cristian crystal curt curtis cynthia dakota dale dallas
    dalton damian dan dana daniel danielle danny darlene darrell darren darryl dave david dawn
    dean deb debbie deborah debra dennis denise derek derrick desiree devin dewayne diana diane
    dick diego dillon dominic don donald donna doris dorothy doug douglas drew duane dustin
    dwayne dwight dylan earl ed eddie edgar eduardo edward edwin eileen elaine eli elijah
    elizabeth ellen elliot emily emma enrique eric erica erik erin ernest ernie esteban ethan
    eugene evan evelyn faith felix fernando floyd francis francisco frank franklin fred freddie
    frederick gabe gabriel gail gary gavin gene george gerald gerardo gina glen glenn gloria
    gordon grace grady graham grant greg gregory guadalupe gus guy hailey hal hank hannah harold
    harry hayden heather hector heidi helen henry herb herbert holly howard hunter ian irene
    isaac isaiah ivan jack jackie jackson jacob jacqueline jaime jake james jamie jan jane janet
    janice jared jarrod jason javier jay jean jeff jeffery jeffrey jen jenna jennifer jenny
    jeremiah jeremy jerome jerry jesse jessica jesus jill jim jimmy jo joan joann joanne jodi
    jody joe joel joey john johnny jon jonathan jordan jorge jose joseph josh joshua joy joyce
    juan judith judy julia julian julie justin kaitlyn karen kari karl kate katherine kathleen
    kathryn kathy katie kay kayla keith kelly ken kendall kenneth kenny kent kerry kevin kim
    kimberly kirk kris kristen kristin kristy kurt kyle lance larry laura lauren laurie lawrence
    leah lee leo leon leonard leroy leslie levi lewis linda lindsay lisa liz logan lonnie loren
    lori lorraine louis luis luke lynn mackenzie madison malcolm mandy manuel marc marcus
    margaret maria marie marilyn mario marion mark marlene marshall martha martin marty marvin
    mary mason matt matthew maureen max megan melanie melissa melvin mercedes micah michael
    michele michelle miguel mike mindy misty mitch mitchell molly monica morgan nancy nate
    nathan nathaniel neal neil nicholas nick nicole noah noel norm norman oliver omar oscar owen
    pablo paige pam pamela pat patricia patrick patty paul paula pedro peggy penny pete peter
    phil philip phillip phyllis preston rachel ralph ramon randall randy ray raymond rebecca
    regina reggie rene renee rex ricardo rich richard rick ricky riley rita rob robert roberta
    roberto robin rocky rod rodney roger roland ron ronald ronnie rose ross roy ruben russ
    russell ruth ryan sally sam samantha samuel sandra sandy sara sarah scott sean sergio seth
    shane shannon sharon shawn shelby shelly sherry shirley sidney spencer stacey stacy stan
    stanley stephanie stephen steve steven stuart sue susan suzanne sylvia tammy tanner tara
    taylor ted teresa terri terry theodore theresa thomas tiffany tim timothy tina toby todd tom
    tommy toni tony tracy travis trent trevor troy tyler valerie vanessa vern vernon veronica
    vicki vicky victor victoria vince vincent virginia wade walter warren wayne wendy wes wesley
    whitney will william willie wyatt zach zachary
    abdul ahmed alejandro andrzej artur carmelo cesar dariusz giuseppe gustavo hassan jakub
    janusz jesús joaquin krzysztof leszek luigi marek marco mateo mohamed mohammed piotr rafael
    raul salvatore sergei stefan tadeusz tomasz vito wojciech zbigniew
  )

  @set MapSet.new(@names)

  @doc "Whether `name` is a common first name, case aside."
  @spec common?(String.t()) :: boolean()
  def common?(name) when is_binary(name), do: MapSet.member?(@set, String.downcase(name))
  def common?(_), do: false
end
