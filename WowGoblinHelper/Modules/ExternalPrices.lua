local _, ns = ...
local WGH = ns.WGH

local ExternalPrices = WGH:RegisterModule("ExternalPrices", {})

function ExternalPrices:IsAvailable()
    if not (WGH.db and WGH.db.settings and WGH.db.settings.useExternalPrices) then
        return false
    end
    return self:HasAuctionator() or self:HasTSM()
end

function ExternalPrices:HasAuctionator()
    return Auctionator ~= nil
        and Auctionator.API ~= nil
        and Auctionator.API.v1 ~= nil
        and Auctionator.API.v1.GetAuctionPriceByItemID ~= nil
end

function ExternalPrices:HasTSM()
    return TSM_API ~= nil and TSM_API.GetCustomPriceValue ~= nil
end

function ExternalPrices:GetPrice(itemID)
    if not itemID or not self:IsAvailable() then
        return nil, nil
    end

    if self:HasAuctionator() then
        local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, WGH.name, itemID)
        if ok and type(price) == "number" and price > 0 then
            return price, "Auctionator"
        end
    end

    if self:HasTSM() then
        local ok, price = pcall(TSM_API.GetCustomPriceValue, "DBMarket", "i:" .. tostring(itemID))
        if ok and type(price) == "number" and price > 0 then
            return price, "TSM"
        end
    end

    return nil, nil
end
