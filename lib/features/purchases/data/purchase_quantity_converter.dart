/// Converts a quantity entered in purchase UI to the product's canonical
/// base unit. Prices and repository quantities remain expressed per base unit.
int purchaseQuantityToBaseUnits({
  required int enteredQuantity,
  required bool packageMode,
  required int packageSize,
}) {
  return packageMode && packageSize > 0
      ? enteredQuantity * packageSize
      : enteredQuantity;
}
