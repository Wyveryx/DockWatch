-- Route-specific departure voice manifest. Runtime lookup uses stable built-in
-- route identity, direction, and tram lane; filenames are never inferred from
-- localized dock names.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW

local function takes(stem, count)
  local base = "Interface\\AddOns\\" .. ADDON .. "\\Sounds\\Voices\\" .. stem
  local files = {}
  for index = 1, count do
    files[index] = base .. string.format("_%02d.ogg", index)
  end
  return files
end

DW.DEPARTURE_VOICES = {
  ["tirisfal-durotar"] = {
    a = takes("dw_tirisfal_durotar_goblin_male_departure", 6),
    b = takes("dw_durotar_tirisfal_goblin_male_departure", 6),
  },
  ["baradin-longwash"] = {
    b = takes("dw_auberdine_menethil_nightelf_male_departure", 6),
  },
  ["westernstrand-longwash"] = {
    a = takes("dw_southshore_auberdine_human_male_departure", 6),
  },
  ["baradin-theramore"] = {
    a = takes("dw_menethil_theramore_human_male_departure", 6),
    b = takes("dw_theramore_menethil_human_female_departure", 6),
  },
  ["gromgol-durotar"] = {
    a = takes("dw_gromgol_durotar_goblin_male_departure", 6),
    b = takes("dw_durotar_gromgol_goblin_female_departure", 6),
  },
  ["bootybay-ratchet"] = {
    a = takes("dw_bootybay_ratchet_goblin_male_departure", 6),
    b = takes("dw_ratchet_bootybay_goblin_male_departure", 6),
  },
  ["stormwind-mistsedge"] = {
    a = takes("dw_stormwind_auberdine_human_female_departure", 6),
    b = takes("dw_auberdine_stormwind_nightelf_male_departure", 6),
  },
  ["gromgol-tirisfal"] = {
    a = takes("dw_gromgol_tirisfal_goblin_male_departure", 6),
    b = takes("dw_tirisfal_gromgol_goblin_male_departure", 6),
  },
  ["mistsedge-rutheran"] = {
    a = takes("dw_auberdine_ruttheran_nightelf_male_departure", 6),
    b = takes("dw_ruttheran_auberdine_nightelf_female_departure", 6),
  },
  ["westernstrand-baradin"] = {
    b = takes("dw_menethil_southshore_human_male_departure", 6),
  },
  ["dalaran-valanaar"] = {
    a = takes("dw_dalaran_valanaar_human_female_departure", 6),
    b = takes("dw_valanaar_dalaran_skyborne_male_departure", 6),
  },
  ["valanaar-skywatcher"] = {
    a = takes("dw_valanaar_skywatcher_skyborne_male_departure", 6),
    b = takes("dw_skywatcher_valanaar_goblin_male_departure", 6),
  },
  ["powderfuse-steamwheedle"] = {
    a = takes("dw_powderfuse_steamwheedle_goblin_female_departure", 6),
    b = takes("dw_steamwheedle_powderfuse_goblin_male_departure", 6),
  },
  ["forgottencoast-feathermoon"] = {
    a = takes("dw_forgottencoast_feathermoon_nightelf_female_departure", 3),
    b = takes("dw_feathermoon_forgottencoast_nightelf_female_departure", 3),
  },
  ["deeprun-tram"] = {
    a = {
      [1] = takes("dw_ironforge_stormwind_gnome_male_departure_portal_side", 6),
      [2] = takes("dw_ironforge_stormwind_gnome_male_departure_far_side", 6),
    },
    b = {
      [1] = takes("dw_stormwind_ironforge_gnome_male_departure_portal_side", 6),
      [2] = takes("dw_stormwind_ironforge_gnome_male_departure_far_side", 6),
    },
  },
}

