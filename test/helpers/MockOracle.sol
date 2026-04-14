// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IOracleReader} from "../../src/interfaces/IOracleReader.sol";

/// @title MockOracle — Configurable price feed for testing
contract MockOracle is IOracleReader {
    mapping(uint256 => uint256) public prices;
    mapping(uint256 => PriceSource) public priceSources;
    uint256 public baseCurrencyUnit = 1e8;
    bool public shouldRevert;

    function setPrice(uint256 reserveId, uint256 price) external {
        prices[reserveId] = price;
    }

    function setPriceSource(uint256 reserveId, PriceSource memory source) external {
        priceSources[reserveId] = source;
    }

    function setBaseCurrencyUnit(uint256 unit_) external {
        baseCurrencyUnit = unit_;
    }

    function setShouldRevert(bool _shouldRevert) external {
        shouldRevert = _shouldRevert;
    }

    function getReservePrice(uint256 reserveId) external view override returns (uint256) {
        require(!shouldRevert, "MockOracle: reverted");
        return prices[reserveId];
    }

    function getReservesPrices(uint256[] calldata reserveIds) external view override returns (uint256[] memory result) {
        require(!shouldRevert, "MockOracle: reverted");
        result = new uint256[](reserveIds.length);
        for (uint256 i; i < reserveIds.length; i++) {
            result[i] = prices[reserveIds[i]];
        }
    }

    function getReserveSource(uint256 reserveId) external view override returns (PriceSource memory) {
        return priceSources[reserveId];
    }

    function BASE_CURRENCY_UNIT() external view override returns (uint256) {
        return baseCurrencyUnit;
    }
}
