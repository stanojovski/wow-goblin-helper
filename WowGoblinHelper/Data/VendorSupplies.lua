local _, ns = ...
local WGH = ns.WGH

local VendorSupplies = {}
WGH.VendorSupplies = VendorSupplies

-- Unlimited NPC Profession, Fishing, Tool & Innkeeper Supplies (per-unit base copper buy price)
-- Prevents scalped AH listings from inflating Craft Cost AND powers concrete NPC -> AH lazy-buyer arbitrage!
local VENDOR_REAGENT_PRICES = {
    -- Fishing Lures & Unlimited Pole (Strong Fishing Pole 6365 excluded — limited 1-stock item!)
    [6529]  = 50,     -- Shiny Bauble
    [6530]  = 100,    -- Nightcrawlers
    [6532]  = 250,    -- Bright Baubles
    [6256]  = 23,     -- Fishing Pole

    -- Trade Tools & Campfire / Enchanting Supplies
    [4471]  = 135,    -- Flint and Tinder
    [2901]  = 81,     -- Mining Pick
    [7005]  = 82,     -- Skinning Knife
    [5956]  = 18,     -- Blacksmith Hammer
    [4470]  = 38,     -- Simple Wood
    [11291] = 4500,   -- Star Wood
    [6217]  = 124,    -- Copper Rod

    -- Alchemy Vials (sold in stacks of 5 by Alchemy/Trade suppliers)
    [3371]  = 4,      -- Empty Vial (20c / 5)
    [3372]  = 40,     -- Leaded Vial (2s / 5)
    [8925]  = 500,    -- Crystal Vial (25s / 5)
    [18256] = 6000,   -- Imbued Vial (3g / 5)

    -- Tailoring & Leatherworking Threads, Bleach & Salt
    [2320]  = 10,     -- Coarse Thread
    [2321]  = 100,    -- Fine Thread
    [4291]  = 500,    -- Silken Thread
    [8343]  = 2000,   -- Heavy Silken Thread
    [14341] = 5000,   -- Rune Thread
    [2324]  = 25,     -- Bleach
    [4289]  = 50,     -- Salt

    -- Tailoring Dyes
    [2604]  = 50,     -- Red Dye
    [6260]  = 50,     -- Blue Dye
    [2605]  = 100,    -- Green Dye
    [4340]  = 350,    -- Gray Dye
    [4341]  = 500,    -- Yellow Dye
    [6261]  = 1000,   -- Orange Dye
    [2325]  = 1000,   -- Black Dye
    [4342]  = 2500,   -- Purple Dye
    [10290] = 2500,   -- Pink Dye

    -- Blacksmithing, Mining & Engineering Supplies
    [2880]  = 100,    -- Weak Flux
    [3466]  = 2000,   -- Strong Flux
    [18567] = 150000, -- Elemental Flux
    [3857]  = 500,    -- Coal
    [4399]  = 2000,   -- Wooden Stock
    [4400]  = 20000,  -- Heavy Stock
    [10647] = 2000,   -- Engineer's Ink
    [10648] = 125,    -- Blank Parchment

    -- Cooking Spices, Waters, Drinks & Quest Tavern Liquors
    [2678]  = 10,     -- Mild Spices
    [2692]  = 40,     -- Hot Spices
    [3713]  = 160,    -- Soothing Spices
    [159]   = 5,      -- Refreshing Spring Water (25c / 5)
    [1179]  = 25,     -- Ice Cold Milk (1s 25c / 5)
    [1205]  = 100,    -- Melon Juice (5s / 5)
    [1708]  = 200,    -- Sweet Nectar (10s / 5)
    [1645]  = 400,    -- Moonberry Juice (20s / 5)
    [8766]  = 800,    -- Morning Glory Dew (40s / 5)
    [2594]  = 15,     -- Flagon of Dwarven Honeymead
    [2596]  = 120,    -- Skin of Dwarven Stout
    [2894]  = 100,    -- Rhapsody Malt
    [2686]  = 50,     -- Thunder Ale
    [2593]  = 150,    -- Flask of Stormwind Port
    [2595]  = 200,    -- Jug of Badlands Bourbon
    [2723]  = 50,     -- Bottle of Dalaran Noir
    [4595]  = 300,    -- Junglevine Wine
    [1941]  = 815,    -- Cask of Merlot (Alliance)

    -- Unlimited 6-Tier NPC Foods (Hunter Pet Diets, Quest Turn-ins & Leveling Convenience)
    [414]   = 5,      -- Dalaran Sharp (25c / 5)
    [422]   = 25,     -- Dwarven Mild (1s 25c / 5)
    [1707]  = 100,    -- Stormwind Brie (5s / 5)
    [3927]  = 200,    -- Fine Aged Cheddar (10s / 5)
    [8932]  = 400,    -- Alterac Swiss (20s / 5)
    [4540]  = 5,      -- Tough Hunk of Bread (25c / 5)
    [4541]  = 25,     -- Freshly Baked Bread (1s 25c / 5)
    [4542]  = 100,    -- Moist Cornbread (5s / 5)
    [4544]  = 200,    -- Mulgore Spice Bread (10s / 5)
    [4601]  = 400,    -- Soft Banana Bread (20s / 5)
    [8950]  = 800,    -- Homemade Cherry Pie (40s / 5)
    [117]   = 5,      -- Tough Jerky (25c / 5)
    [2287]  = 25,     -- Haunch of Meat (1s 25c / 5)
    [3770]  = 100,    -- Mutton Chop (5s / 5)
    [3771]  = 200,    -- Wild Hog Shank (10s / 5)
    [4599]  = 400,    -- Cured Ham Steak (20s / 5)
    [8952]  = 800,    -- Roasted Quail (40s / 5)
    [787]   = 5,      -- Slitherskin Mackerel (25c / 5)
    [4592]  = 25,     -- Longjaw Mud Snapper (1s 25c / 5)
    [4593]  = 100,    -- Bristle Whisker Catfish (5s / 5)
    [4594]  = 200,    -- Rockscale Cod (10s / 5)
    [21552] = 400,    -- Striped Yellowtail (20s / 5)
    [8957]  = 800,    -- Spinefin Halibut (40s / 5)
    [4536]  = 5,      -- Shiny Red Apple (25c / 5)
    [4537]  = 25,     -- Tel'Abim Banana (1s 25c / 5)
    [4538]  = 100,    -- Snapvine Watermelon (5s / 5)
    [4539]  = 200,    -- Goldenbark Apple (10s / 5)
    [4602]  = 400,    -- Moon Harvest Pumpkin (20s / 5)
    [8953]  = 800,    -- Deep Fried Plantains (40s / 5)
    [4604]  = 5,      -- Forest Mushroom Cap (25c / 5)
    [4605]  = 25,     -- Red-speckled Mushroom (1s 25c / 5)
    [4606]  = 100,    -- Spongy Morel (5s / 5)
    [4607]  = 200,    -- Delicious Cave Mold (10s / 5)
    [4608]  = 400,    -- Raw Black Truffle (20s / 5)
    [8948]  = 800,    -- Dried King Bolete (40s / 5)

    -- Rogue Poison Supplies, Class Reagents & Endgame Ammo
    [5140]  = 25,     -- Flash Powder
    [2928]  = 20,     -- Dust of Decay
    [2930]  = 50,     -- Essence of Pain
    [5173]  = 100,    -- Deathweed
    [8924]  = 100,    -- Dust of Deterioration
    [8923]  = 200,    -- Essence of Agony
    [17020] = 1000,   -- Arcane Powder
    [17031] = 1000,   -- Rune of Teleportation
    [17032] = 2000,   -- Rune of Portals
    [17030] = 2000,   -- Ankh
    [17028] = 700,    -- Holy Candle
    [17029] = 1000,   -- Sacred Candle
    [17021] = 700,    -- Wild Berries
    [17026] = 1000,   -- Wild Thornroot
    [17034] = 200,    -- Maple Seed
    [17035] = 400,    -- Stranglethorn Seed
    [17036] = 800,    -- Ashwood Seed
    [17037] = 1400,   -- Hornbeam Seed
    [17038] = 2000,   -- Ironwood Seed
    [5565]  = 5000,   -- Infernal Stone
    [16583] = 10000,  -- Demonic Figurine
    [17033] = 2000,   -- Symbol of Divinity
    [11285] = 5,      -- Jagged Arrow (10s / 200)
    [11284] = 5,      -- Accurate Slugs (10s / 200)

    -- Unlimited NPC Companion Pets (Non-BoP Cages & Carriers — Great for Faction & Neutral AH!)
    [8485]  = 4000,   -- Cat Carrier (Bombay) (Alliance)
    [8486]  = 4000,   -- Cat Carrier (Cornish Rex) (Alliance)
    [8487]  = 4000,   -- Cat Carrier (Orange Tabby) (Alliance)
    [8488]  = 4000,   -- Cat Carrier (Silver Tabby) (Alliance)
    [8497]  = 2000,   -- Rabbit Crate (Snowshoe) (Alliance)
    [8500]  = 5000,   -- Great Horned Owl (Alliance)
    [8501]  = 5000,   -- Hawk Owl (Alliance)
    [10360] = 5000,   -- Black Kingsnake (Horde)
    [10361] = 5000,   -- Brown Snake (Horde)
    [10392] = 5000,   -- Crimson Snake (Horde)
    [10393] = 5000,   -- Cockroach (Horde)
    [10394] = 5000,   -- Prairie Dog Whistle (Horde)
    [8495]  = 4000,   -- Parrot Cage (Senegal) (Booty Bay)
    [8496]  = 4000,   -- Parrot Cage (Cockatiel) (Booty Bay)
    [11023] = 10000,  -- Ancona Chicken (Thousand Needles)

    -- Unlimited Profession Training Books & Manuals (Non-BoP)
    [16083] = 10000,  -- Expert Fishing - The Bass and You (Old Man Heming, Booty Bay)
    [16072] = 10000,  -- Expert Cookbook (Shandrina, Ashenvale / Wulan, Desolace)
    [16084] = 10000,  -- Expert First Aid - Under Wraps (Deneb Walker, Arathi / Balai Lok'Wein, Dustwallow)
    [16112] = 2200,   -- Manual: Heavy Silk Bandage
    [16113] = 5000,   -- Manual: Mageweave Bandage

    -- Unlimited NPC Cooking, Fishing, Tailoring & Engineering Recipes (Strictly Unlimited Stock & Non-BoP)
    [6325]  = 40,     -- Recipe: Brilliant Smallfish
    [6326]  = 40,     -- Recipe: Slitherskin Mackerel
    [6328]  = 400,    -- Recipe: Longjaw Mud Snapper
    [6329]  = 400,    -- Recipe: Loch Frenzy Delight (Alliance)
    [6330]  = 1200,   -- Recipe: Bristle Whisker Catfish
    [6368]  = 400,    -- Recipe: Rainbow Fin Albacore
    [6369]  = 2200,   -- Recipe: Rockscale Cod
    [17062] = 2200,   -- Recipe: Mithril Head Trout
    [21099] = 500,    -- Recipe: Smoked Sagefish
    [21219] = 500,    -- Recipe: Sagefish Delight
    [2889]  = 240,    -- Recipe: Beer Basted Boar Ribs (Alliance)
    [3678]  = 400,    -- Recipe: Crocolisk Steak (Alliance)
    [3679]  = 400,    -- Recipe: Blood Sausage (Alliance)
    [3680]  = 1600,   -- Recipe: Murloc Fin Soup (Alliance)
    [3681]  = 800,    -- Recipe: Crocolisk Gumbo (Alliance)
    [3682]  = 1200,   -- Recipe: Curiously Tasty Omelet
    [3683]  = 1200,   -- Recipe: Gooey Spider Cake (Alliance)
    [5485]  = 400,    -- Recipe: Fillet of Frenzy (Alliance)
    [5483]  = 140,    -- Recipe: Scorpid Surprise (Horde)
    [5484]  = 240,    -- Recipe: Roasted Kodo Meat (Horde)
    [5486]  = 440,    -- Recipe: Strider Stew (Horde)
    [5488]  = 400,    -- Recipe: Crispy Lizard Tail (Horde)
    [12226] = 40,     -- Recipe: Crispy Bat Wing (Horde)
    [3735]  = 1800,   -- Recipe: Hot Lion Chops (Horde)
    [20075] = 2000,   -- Recipe: Heavy Crocolisk Stew (Horde)
    [5489]  = 1200,   -- Recipe: Lean Venison
    [12227] = 1600,   -- Recipe: Roast / Lean Wolf Steak
    [12228] = 5000,   -- Recipe: Roast Raptor
    [12229] = 10000,  -- Recipe: Hot Wolf Ribs
    [12231] = 3000,   -- Recipe: Jungle Stew
    [12232] = 5000,   -- Recipe: Carrion Surprise
    [12233] = 3000,   -- Recipe: Mystery Stew
    [12239] = 7000,   -- Recipe: Dragonbreath Chili
    [12240] = 7000,   -- Recipe: Heavy Kodo Stew
    [16767] = 3000,   -- Recipe: Undermine Clam Chowder
    [13939] = 16000,  -- Recipe: Spotted Yellowtail
    [13940] = 16000,  -- Recipe: Cooked Glossy Mightfish
    [13941] = 16000,  -- Recipe: Filet of Redgill
    [13942] = 16000,  -- Recipe: Grilled Squid
    [13943] = 16000,  -- Recipe: Hot Smoked Bass
    [13945] = 20000,  -- Recipe: Nightfin Soup
    [13946] = 20000,  -- Recipe: Poached Sunscale Salmon
    [13947] = 20000,  -- Recipe: Lobster Stew
    [13948] = 20000,  -- Recipe: Mightfish Steak
    [13949] = 20000,  -- Recipe: Baked Salmon
    [16110] = 12000,  -- Recipe: Monster Omelet
    [16111] = 12000,  -- Recipe: Spiced Chili Crab
    [18046] = 12000,  -- Recipe: Tender Wolf Steak
    [6270]  = 100,    -- Pattern: Blue Linen Vest
    [6272]  = 200,    -- Pattern: Blue Linen Robe
    [6274]  = 400,    -- Pattern: Blue Overalls
    [5771]  = 200,    -- Pattern: Red Linen Bag
    [5772]  = 500,    -- Pattern: Red Woolen Bag
    [10314] = 1000,   -- Pattern: Lavender Mageweave Shirt
    [10317] = 1200,   -- Pattern: Pink Mageweave Shirt
    [10321] = 1600,   -- Pattern: Tuxedo Shirt
    [10323] = 2000,   -- Pattern: Tuxedo Pants
    [10326] = 2500,   -- Pattern: Tuxedo Jacket
    [18648] = 2000,   -- Schematic: Green Firework
}

local VENDOR_SUPPLY_SOURCES = {
    [6529] = "Fishing Supplier", [6530] = "Fishing Supplier", [6532] = "Fishing Supplier",
    [6256] = "Fishing Supplier",
    [4471] = "General / Trade Supplier", [2901] = "Mining / Trade Supplier",
    [7005] = "Trade Supplier", [5956] = "Blacksmith / Trade Supplier",
    [4470] = "Trade / Enchanting Supplier", [11291] = "Enchanting / Trade Supplier", [6217] = "Enchanting / Trade Supplier",
    [3371] = "Alchemy / Trade Supplier", [3372] = "Alchemy / Trade Supplier",
    [8925] = "Alchemy / Trade Supplier", [18256] = "Alchemy / Trade Supplier",
    [2320] = "Tailoring / Trade Supplier", [2321] = "Tailoring / Trade Supplier",
    [4291] = "Tailoring / Trade Supplier", [8343] = "Tailoring / Trade Supplier",
    [14341] = "Tailoring / Trade Supplier", [2324] = "Tailoring / Trade Supplier", [4289] = "Leatherworking / Trade Supplier",
    [2604] = "Tailoring Supplier", [6260] = "Tailoring Supplier", [2605] = "Tailoring Supplier",
    [4340] = "Tailoring Supplier", [4341] = "Tailoring Supplier", [6261] = "Tailoring Supplier",
    [2325] = "Tailoring Supplier", [4342] = "Tailoring Supplier", [10290] = "Tailoring Supplier",
    [2880] = "Blacksmithing Supplier", [3466] = "Blacksmithing Supplier",
    [18567] = "Blacksmithing Supplier", [3857] = "Blacksmith / Mining Supplier",
    [4399] = "Engineering / Trade Supplier", [4400] = "Engineering / Trade Supplier",
    [10647] = "Engineering Supplier", [10648] = "Engineering / Trade Supplier",
    [2593] = "Innkeeper / Bartender", [2595] = "Innkeeper / Bartender", [2723] = "Innkeeper / Wine Vendor",
    [4595] = "Innkeeper / Bartender (STV)", [1941] = "Roberto Pupellyverbos (Stormwind)",
    [5140] = "Poison / Shady Supplier", [2928] = "Poison Supplier", [2930] = "Poison Supplier",
    [5173] = "Poison Supplier", [8924] = "Poison Supplier", [8923] = "Poison Supplier",
    [17020] = "Reagent Supplier", [17031] = "Reagent Supplier", [17032] = "Reagent Supplier",
    [17030] = "Reagent Supplier", [17028] = "Reagent Supplier", [17029] = "Reagent Supplier",
    [17021] = "Reagent Supplier", [17026] = "Reagent Supplier",
    [17034] = "Reagent Supplier", [17035] = "Reagent Supplier", [17036] = "Reagent Supplier",
    [17037] = "Reagent Supplier", [17038] = "Reagent Supplier",
    [5565] = "Reagent Supplier", [16583] = "Reagent Supplier",
    [17033] = "Reagent Supplier (Alliance)",
    [11285] = "Ammo / General Supplier", [11284] = "Ammo / General Supplier",
    [8485] = "Donni Anthania (Elwynn Forest)", [8486] = "Donni Anthania (Elwynn Forest)",
    [8487] = "Donni Anthania (Elwynn Forest)", [8488] = "Donni Anthania (Elwynn Forest)",
    [8497] = "Yarlyn Amberstill (Dun Morogh)",
    [8500] = "Shylenai (Darnassus)", [8501] = "Shylenai (Darnassus)",
    [10360] = "Xan'tish (Orgrimmar)", [10361] = "Xan'tish (Orgrimmar)", [10392] = "Xan'tish (Orgrimmar)",
    [10393] = "Jeremiah Payson (Undercity)", [10394] = "Halpa (Thunder Bluff)",
    [8495] = "Narkk (Booty Bay)", [8496] = "Narkk (Booty Bay)",
    [11023] = "Magus Tirth / Plucky Johnson (Thousand Needles)",
    [16083] = "Old Man Heming (Booty Bay)",
    [16072] = "Shandrina (Ashenvale) / Wulan (Desolace)",
    [16084] = "Deneb Walker (Arathi) / Balai Lok'Wein (Dustwallow)",
    [16112] = "Deneb Walker (Arathi) / Balai Lok'Wein (Dustwallow)",
    [16113] = "Deneb Walker (Arathi) / Balai Lok'Wein (Dustwallow)",
    [6325] = "Fishing Supplier", [6326] = "Fishing Supplier", [6328] = "Fishing Supplier",
    [6329] = "Khara Deepwater (Loch Modan)", [6330] = "Fishing / Food Vendor",
    [6368] = "Fishing Supplier", [6369] = "Fishing Supplier", [17062] = "Fishing Supplier",
    [21099] = "Kelsey Yance (Booty Bay)", [21219] = "Kelsey Yance (Booty Bay)",
    [2889] = "Kendor Kabonka (Stormwind)", [3678] = "Kendor Kabonka (Stormwind)",
    [3679] = "Kendor Kabonka (Stormwind)", [3680] = "Kendor Kabonka (Stormwind)",
    [3681] = "Kendor Kabonka (Stormwind)",
    [3682] = "Kendor Kabonka (Stormwind) / Keena (Arathi)", [3683] = "Kendor Kabonka (Stormwind)",
    [5485] = "Laird (Darkshore)",
    [5483] = "Grimtak (Durotar)", [5484] = "Wunna Darkmane (Mulgore)",
    [5486] = "Tari'qa (Crossroads)", [5488] = "Tari'qa (Crossroads)",
    [12226] = "Abigail Shiel (Tirisfal Glades)", [3735] = "Zargh (Crossroads)",
    [20075] = "Ogg'marr (Dustwallow Marsh)",
    [5489] = "Ulthaan (Ashenvale) / Vendor-Tron 1000 (Desolace)",
    [12227] = "Dirge Quikcleave (Gadgetzan)", [12228] = "Corporal Bluth (STV) / Hammon Karwn (Arathi)",
    [12229] = "Vivianna / Sheendra Tallgrass (Feralas)", [12231] = "Corporal Bluth / Nerrist (STV)",
    [12232] = "Hammon Karwn (Arathi) / Ogg'marr (Dustwallow)", [12233] = "Vivianna (Feralas) / Ogg'marr (Dustwallow)",
    [12239] = "Helenia Olden (Dustwallow) / Bale (Felwood)",
    [12240] = "Janet Hommers / Kireena (Desolace)",
    [16767] = "Jabbey (Steamwheedle Port, Tanaris)",
    [13939] = "Gikkix (Steamwheedle Port, Tanaris)", [13940] = "Gikkix (Steamwheedle Port, Tanaris)",
    [13941] = "Kelsey Yance (Booty Bay)", [13942] = "Gikkix (Steamwheedle Port, Tanaris)",
    [13943] = "Kelsey Yance (Booty Bay)", [13945] = "Gikkix (Steamwheedle Port, Tanaris)",
    [13946] = "Gikkix (Steamwheedle Port, Tanaris)",
    [13947] = "Vivianna / Sheendra Tallgrass (Feralas)", [13948] = "Vivianna / Sheendra Tallgrass (Feralas)",
    [13949] = "Vivianna / Sheendra Tallgrass (Feralas)",
    [16110] = "Himmik (Everlook, Winterspring)", [16111] = "Krinkle Goodsteel (Gadgetzan)",
    [18046] = "Dirge Quikcleave (Gadgetzan)",
    [6270] = "Tailoring Supplier", [6272] = "Tailoring Supplier", [6274] = "Tailoring Supplier",
    [5771] = "Tailoring Supplier", [5772] = "Tailoring Supplier",
    [10314] = "Tailoring Supplier", [10317] = "Tailoring Supplier",
    [10321] = "Tailoring Supplier", [10323] = "Tailoring Supplier", [10326] = "Tailoring Supplier",
    [18648] = "Engineering Supplier (Ratchet / Gadgetzan)",
}

-- Faction-exclusive vendor supplies (prevent suggesting enemy-only vendors)
local ALLIANCE_ONLY_SUPPLIES = {
    [2596] = true,  -- Skin of Dwarven Stout
    [2894] = true,  -- Rhapsody Malt
    [2686] = true,  -- Thunder Ale
    [1941] = true,  -- Cask of Merlot
    [17033] = true, -- Symbol of Divinity
    [8485] = true,  -- Cat Carrier (Bombay)
    [8486] = true,  -- Cat Carrier (Cornish Rex)
    [8487] = true,  -- Cat Carrier (Orange Tabby)
    [8488] = true,  -- Cat Carrier (Silver Tabby)
    [8497] = true,  -- Rabbit Crate (Snowshoe)
    [8500] = true,  -- Great Horned Owl
    [8501] = true,  -- Hawk Owl
    [6329] = true,  -- Recipe: Loch Frenzy Delight
    [2889] = true,  -- Recipe: Beer Basted Boar Ribs
    [3678] = true,  -- Recipe: Crocolisk Steak
    [3679] = true,  -- Recipe: Blood Sausage
    [3680] = true,  -- Recipe: Murloc Fin Soup
    [3681] = true,  -- Recipe: Crocolisk Gumbo
    [3683] = true,  -- Recipe: Gooey Spider Cake
    [5485] = true,  -- Recipe: Fillet of Frenzy
}

local HORDE_ONLY_SUPPLIES = {
    [10360] = true, -- Black Kingsnake
    [10361] = true, -- Brown Snake
    [10392] = true, -- Crimson Snake
    [10393] = true, -- Cockroach
    [10394] = true, -- Prairie Dog Whistle
    [5483] = true,  -- Recipe: Scorpid Surprise
    [5484] = true,  -- Recipe: Roasted Kodo Meat
    [5486] = true,  -- Recipe: Strider Stew
    [5488] = true,  -- Recipe: Crispy Lizard Tail
    [12226] = true, -- Recipe: Crispy Bat Wing
    [3735] = true,  -- Recipe: Hot Lion Chops
    [20075] = true, -- Recipe: Heavy Crocolisk Stew
}

VendorSupplies.PRICES = VENDOR_REAGENT_PRICES
VendorSupplies.SOURCES = VENDOR_SUPPLY_SOURCES
VendorSupplies.ALLIANCE_ONLY = ALLIANCE_ONLY_SUPPLIES
VendorSupplies.HORDE_ONLY = HORDE_ONLY_SUPPLIES
