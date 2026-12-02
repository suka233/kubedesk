import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { TOKEN_KEY } from "../app/auth";
import { db } from "../mocks/db";
import { DEMO_ACCOUNT } from "../mocks/demo-account";
import { renderApp } from "../test/render";

type User = ReturnType<typeof userEvent.setup>;

const signInButton = () => screen.getByRole("button", { name: "Sign in" });
const imageButton = () => screen.getByRole("button", { name: /Verification image/ });
const answerBox = () => screen.getByLabelText("Verification image", { selector: "input" });

/** The characters of the newest image the server drew. */
const latestAnswer = () => [...db.loginProtection.captchas.values()].at(-1) ?? "";
const newestImageId = () => [...db.loginProtection.captchas.keys()].at(-1);

async function openForm(username = "mei.lin", password = "not-the-password") {
  const { history } = renderApp("/login");
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText("Username"), username);
  await user.type(screen.getByLabelText("Password"), password);
  return { user, history };
}

/** Presses Sign in and waits for the answer to come back. */
async function submit(user: User) {
  await user.click(signInButton());
  await waitFor(() => expect(signInButton()).toBeEnabled());
}

/** Waits until a picture is on screen and the answer box can be typed in. */
async function pictureReady() {
  await waitFor(() => {
    expect(imageButton().querySelector("img")).not.toBeNull();
    expect(answerBox()).toBeEnabled();
  });
}

/** Three wrong passwords, then the attempt that is told to answer an image. */
async function reachImage(user: User) {
  for (let i = 0; i < 3; i++) await submit(user);
  await user.click(signInButton());
  await screen.findByRole("button", { name: /Verification image/ });
  await pictureReady();
}

/** Answers the picture correctly and presses Sign in; the password stays wrong. */
async function answerAndSubmit(user: User) {
  await pictureReady();
  await user.type(answerBox(), latestAnswer());
  await user.click(signInButton());
}

describe("wrong credentials", () => {
  test("an account that does not exist reads the same as a wrong password", async () => {
    const { user } = await openForm("nobody.here", "whatever");
    await user.click(signInButton());
    expect(await screen.findByRole("alert")).toHaveTextContent("Incorrect username or password.");
  });

  test("a wrong password gives that sentence too", async () => {
    const { user } = await openForm("mei.lin", "not-the-password");
    await user.click(signInButton());
    expect(await screen.findByRole("alert")).toHaveTextContent("Incorrect username or password.");
  });

  test("says it in Chinese as one plain sentence", async () => {
    renderApp("/login", { locale: "zh" });
    const user = userEvent.setup();
    await user.type(await screen.findByLabelText("用户名"), "nobody.here");
    await user.type(screen.getByLabelText("密码"), "x");
    await user.click(screen.getByRole("button", { name: "登录" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("账号或密码错误。");
  });
});

describe("wrong two-step code", () => {
  test("is told apart from a wrong password and leaves the code box ready for another try", async () => {
    // The server answers a wrong code with the same error as a wrong password.
    const { user } = await openForm(DEMO_ACCOUNT.username, DEMO_ACCOUNT.password);
    await user.click(signInButton());
    const box = await screen.findByLabelText("Verification code");
    await user.type(box, "000000");

    expect(await screen.findByRole("alert")).toHaveTextContent("That code is not valid.");
    expect(screen.queryByText("Incorrect username or password.")).not.toBeInTheDocument();
    await waitFor(() => expect(box).toHaveValue(""));
    expect(box).toHaveFocus();
  });

  test("the fifth wrong code starts the wait right away", async () => {
    db.loginProtection.lockSeconds = 45;
    db.loginProtection.failures = 4;
    const { user } = await openForm(DEMO_ACCOUNT.username, DEMO_ACCOUNT.password);
    // Four wrong tries already behind it, so an image is wanted before anything else.
    await user.click(signInButton());
    await pictureReady();
    await user.type(answerBox(), latestAnswer());
    await user.click(signInButton());
    await user.type(await screen.findByLabelText("Verification code"), "000000");
    // The code step brings a fresh image of its own, which has to be answered too.
    await pictureReady();
    await user.type(answerBox(), latestAnswer());
    await user.click(screen.getByRole("button", { name: "Verify and sign in" }));

    await screen.findByText(/Try again in 4\d seconds/);
    expect(screen.queryByText("That code is not valid.")).not.toBeInTheDocument();
  });
});

describe("verification image", () => {
  test("stays out of the way until several attempts have failed", async () => {
    const { user } = await openForm();
    await submit(user);
    await submit(user);
    expect(screen.queryByRole("button", { name: /Verification image/ })).not.toBeInTheDocument();
  });

  test("appears with an answer box once the server asks for it", async () => {
    const { user } = await openForm();
    await reachImage(user);

    expect(answerBox()).toHaveFocus();
    expect(screen.getByRole("alert")).toHaveTextContent("Enter the characters in the image");
    // Nothing to send until it is answered.
    expect(signInButton()).toBeDisabled();
  });

  test("selecting the picture, or Try another, swaps it for a new one", async () => {
    const { user } = await openForm();
    await reachImage(user);
    const first = newestImageId();
    await user.type(answerBox(), "abc");

    await user.click(imageButton());
    await waitFor(() => expect(newestImageId()).not.toBe(first));
    await pictureReady();
    expect(answerBox()).toHaveValue("");

    const second = newestImageId();
    await user.click(screen.getByRole("button", { name: "Try another" }));
    await waitFor(() => expect(newestImageId()).not.toBe(second));
  });

  test("a wrong answer empties the box and brings a new picture", async () => {
    const { user } = await openForm();
    await reachImage(user);
    const before = newestImageId();

    await user.type(answerBox(), "WRONG");
    await user.click(signInButton());

    expect(await screen.findByText(/That was not right/)).toBeInTheDocument();
    await pictureReady();
    expect(answerBox()).toHaveValue("");
    expect(newestImageId()).not.toBe(before);
    expect(answerBox()).toHaveFocus();
  });

  test("the right answer signs in, whatever its case", async () => {
    const { user } = await openForm("mei.lin", DEMO_ACCOUNT.password);
    // Hurt the count without needing a second account: three wrong tries first.
    await user.clear(screen.getByLabelText("Password"));
    await user.type(screen.getByLabelText("Password"), "nope");
    await reachImage(user);
    await user.clear(screen.getByLabelText("Password"));
    await user.type(screen.getByLabelText("Password"), DEMO_ACCOUNT.password);

    await pictureReady();
    await user.type(answerBox(), latestAnswer().toLowerCase());
    await user.click(signInButton());

    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).toContain("refresh_token");
  });

  test("with two-step verification the code step asks for a fresh picture next to the code", async () => {
    const { user } = await openForm(DEMO_ACCOUNT.username, "nope");
    await reachImage(user);
    await user.clear(screen.getByLabelText("Password"));
    await user.type(screen.getByLabelText("Password"), DEMO_ACCOUNT.password);
    await pictureReady();
    await user.type(answerBox(), latestAnswer());
    const spent = latestAnswer();
    await user.click(signInButton());

    expect(
      await screen.findByRole("heading", { name: "Two-step verification" }),
    ).toBeInTheDocument();
    // The first picture was used up by the password step, so the code step brings another.
    await pictureReady();
    expect(db.loginProtection.captchas.size).toBe(1);
    expect([...db.loginProtection.captchas.values()]).not.toContain(spent);

    // Six digits alone do not send it: the picture still has to be answered.
    await user.type(screen.getByLabelText("Verification code"), DEMO_ACCOUNT.totp);
    expect(screen.getByRole("button", { name: "Verify and sign in" })).toBeDisabled();

    await user.type(answerBox(), latestAnswer());
    await user.click(screen.getByRole("button", { name: "Verify and sign in" }));
    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
  });
});

describe("cooldown", () => {
  /** Two wrong passwords with a right picture each time: the fifth failure starts the wait. */
  async function reachCooldown(user: User) {
    await reachImage(user);
    await answerAndSubmit(user);
    await answerAndSubmit(user);
  }

  test("says how long to wait and keeps the button off", async () => {
    db.loginProtection.lockSeconds = 45;
    const { user } = await openForm();
    await reachCooldown(user);

    await screen.findByText(/Try again in 4\d seconds/);
    expect(signInButton()).toBeDisabled();
    // The page also keeps still about it for a screen reader.
    expect(screen.getByRole("status")).toHaveTextContent(/paused/);
    // A cooldown does not use up the picture on screen.
    expect(imageButton().querySelector("img")).not.toBeNull();
  });

  test("the fifth wrong password answers with the wait itself", async () => {
    db.loginProtection.lockSeconds = 45;
    const { user } = await openForm();
    await reachImage(user);
    await answerAndSubmit(user);
    // The fourth one is only a wrong password.
    expect(await screen.findByRole("alert")).toHaveTextContent("Incorrect username or password.");

    await answerAndSubmit(user);
    await screen.findByText(/Try again in 4\d seconds/);
    // No "wrong password" sentence next to it: the wait is the whole answer.
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  test("shows a long wait as minutes and seconds", async () => {
    db.loginProtection.lockSeconds = 125;
    const { user } = await openForm();
    await reachCooldown(user);
    await screen.findByText(/Try again in 2 min 0[45] s/);
  });

  test("counts down, and opens the form again at the end", async () => {
    db.loginProtection.lockSeconds = 2;
    const { user } = await openForm();
    await reachCooldown(user);
    await screen.findByText(/Try again in [12] seconds?/);
    expect(signInButton()).toBeDisabled();

    expect(await screen.findByText("The wait is over. You can try again.")).toBeInTheDocument();
    expect(screen.queryByText(/Try again in/)).not.toBeInTheDocument();
    // The picture is still there to answer.
    expect(imageButton().querySelector("img")).not.toBeNull();
  });

  test("Enter does not send a password while the wait lasts", async () => {
    db.loginProtection.lockSeconds = 30;
    const { user } = await openForm();
    await reachCooldown(user);
    await screen.findByText(/Try again in/);
    const calls = db.loginLogs.length;

    await user.type(screen.getByLabelText("Password"), "{Enter}");
    expect(db.loginLogs).toHaveLength(calls);
  });
});
