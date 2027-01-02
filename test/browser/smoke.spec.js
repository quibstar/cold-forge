import { test, expect } from "@playwright/test";

/**
 * The behaviour that only exists in a browser.
 *
 * Everything else is covered by `mix test`, which renders HTML on the server
 * and never runs a stylesheet or a line of client JS. That blind spot is not
 * theoretical: the old mobile sidebar was completely broken — it did not open at
 * all — while every server-side test passed, because the markup was correct
 * and the failure was in CSS.
 *
 * So these cover only what needs a real browser: viewport-dependent layout,
 * class-driven visibility, focus, and keyboard handling. Anything assertable
 * from rendered HTML belongs in the Elixir suite, which is far faster.
 */

// Every test starts signed in: the session is established once in
// global-setup.js and reused, so nothing here spends time — or flakes — on a
// log-in form that is not what it is testing.
async function open(page, path) {
  await page.goto(path);
  // Typing or clicking before LiveView has connected is lost: the page arrives
  // as static HTML and the websocket's first patch replaces it.
  await page.waitForSelector("[data-phx-main].phx-connected");
}

test.describe("account menu", () => {
  test("opens, and closes itself on navigation", async ({ page }) => {
    await open(page, "/admin");

    const menu = page.locator("#account-menu");
    await expect(menu).toBeHidden();

    await page.locator("#account-menu-button").click();
    await expect(menu).toBeVisible();

    // The old sidebar once stayed open on top of the page it had just taken
    // you to. The menu must not.
    await menu.getByRole("link", { name: "Daily report" }).click();
    await expect(page).toHaveURL(/\/admin\/report/);
    await expect(menu).toBeHidden();
  });

  test("closes when you click the page", async ({ page }) => {
    await open(page, "/admin");

    await page.locator("#account-menu-button").click();
    await expect(page.locator("#account-menu")).toBeVisible();
    await page.locator("main").click({ position: { x: 5, y: 300 } });
    await expect(page.locator("#account-menu")).toBeHidden();
  });
});

test.describe("project page", () => {
  test("every tab fits without scrolling sideways", async ({ page }) => {
    await open(page, "/admin");
    await page.locator("#projects h2 a").first().click();

    const tabs = page.locator("#place-tabs");
    await expect(tabs.getByRole("link")).toHaveCount(5);
    for (const tab of await tabs.getByRole("link").all()) {
      await expect(tab).toBeInViewport({ ratio: 1 });
    }
  });
});

test.describe("search palette", () => {
  test.skip(({ isMobile }) => isMobile, "the ⌘K path is a desktop affordance");

  test("opens focused, searches, and closes on Escape", async ({ page }) => {
    await open(page, "/admin");

    const modal = page.locator("#search-palette .modal");
    const input = page.locator("#palette-input");

    await expect(modal).not.toHaveClass(/modal-open/);

    await page.getByRole("button", { name: /search/i }).first().click();
    await expect(modal).toHaveClass(/modal-open/);
    // Focus is the whole point of a palette; typing must land without a click.
    await expect(input).toBeFocused();

    await page.keyboard.type("Exterior");
    await expect(page.locator("#search-palette")).toContainText("ExteriorPro");

    await page.keyboard.press("Escape");
    await expect(modal).not.toHaveClass(/modal-open/);
  });

  test("opens on the keyboard shortcut", async ({ page }) => {
    await open(page, "/admin");

    // Spelled out per platform rather than relying on "ControlOrMeta", which
    // did not reach the page handler here.
    await page.keyboard.press(process.platform === "darwin" ? "Meta+k" : "Control+k");
    await expect(page.locator("#search-palette .modal")).toHaveClass(/modal-open/);
    await expect(page.locator("#palette-input")).toBeFocused();
  });
});

test.describe("theme", () => {
  test("switching to dark actually repaints", async ({ page }) => {
    await open(page, "/admin");

    const root = page.locator("html");
    await page.locator("#account-menu-button").click();
    await page.locator("[data-phx-theme='dark']").click();
    await expect(root).toHaveAttribute("data-theme", "dark");

    await page.locator("[data-phx-theme='light']").click();
    await expect(root).toHaveAttribute("data-theme", "light");
  });
});
