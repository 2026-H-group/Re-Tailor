const listedDates = {
  1: "2026-09-17",
  2: "2026-09-16",
  3: "2026-09-15",
  4: "2026-09-14",
  5: "2026-09-13",
  6: "2026-09-12",
  7: "2026-09-11",
  8: "2026-09-10"
};
const products = (window.reTailorProducts || []).map((product) => ({
  ...product,
  listedAt: listedDates[product.id] || ""
}));
const favorites = new Set(JSON.parse(localStorage.getItem("reTailorFavorites") || "[]").map(Number));
const cartItems = new Set(JSON.parse(localStorage.getItem("reTailorCart") || "[]").map(Number));

function formatDate(iso) {
  const date = new Date(iso + "T00:00:00");
  return `${date.getMonth() + 1}/${date.getDate()} 出品`;
}

function cardTemplate(product) {
  const isFavorite = favorites.has(product.id);
  const isInCart = cartItems.has(product.id);
  return `
    <article class="product-card">
      <a class="product-image" href="detail.html?id=${product.id}" aria-label="${product.name}の商品詳細">${product.category}</a>
      <div class="product-info">
        <a class="product-name" href="detail.html?id=${product.id}">${product.name}</a>
        <p class="product-meta">${formatDate(product.listedAt)}</p>
        <div class="product-footer">
          <span class="product-price">¥${product.price.toLocaleString()}</span>
          <div class="product-actions">
            <button class="icon-toggle${isFavorite ? " liked" : ""}" type="button" data-action="like" data-id="${product.id}" aria-label="${isFavorite ? "お気に入りを解除" : "お気に入りに追加"}" aria-pressed="${isFavorite}" title="${isFavorite ? "お気に入りを解除" : "お気に入りに追加"}">
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1.1-1.1a5.5 5.5 0 0 0-7.8 7.8l1.1 1.1L12 21l7.8-7.5 1.1-1.1a5.5 5.5 0 0 0-.1-7.8Z"/></svg>
            </button>
            <button class="icon-toggle${isInCart ? " added" : ""}" type="button" data-action="cart" data-id="${product.id}" aria-label="${isInCart ? "カートから削除" : "カートに追加"}" aria-pressed="${isInCart}" title="${isInCart ? "カートから削除" : "カートに追加"}">
              <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="9" cy="20" r="1.5"/><circle cx="17" cy="20" r="1.5"/><path d="M2.5 3h2l2.2 11.4a2 2 0 0 0 2 1.6h7.6a2 2 0 0 0 2-1.6L20 7H5.3"/></svg>
            </button>
          </div>
        </div>
      </div>
    </article>`;
}

function renderProducts() {
  const list = document.getElementById("productList");
  const empty = document.getElementById("emptyState");
  const items = [...products].sort((a, b) => b.listedAt.localeCompare(a.listedAt));

  if (!items.length) {
    empty.hidden = false;
    list.innerHTML = "";
    return;
  }

  empty.hidden = true;
  list.innerHTML = items.map(cardTemplate).join("");
}

document.getElementById("productList").addEventListener("click", (event) => {
  const button = event.target.closest(".icon-toggle");
  if (!button) return;

  const id = Number(button.dataset.id);
  const items = button.dataset.action === "like" ? favorites : cartItems;
  items.has(id) ? items.delete(id) : items.add(id);
  localStorage.setItem(button.dataset.action === "like" ? "reTailorFavorites" : "reTailorCart", JSON.stringify([...items]));
  renderProducts();
});

document.addEventListener("DOMContentLoaded", renderProducts);
