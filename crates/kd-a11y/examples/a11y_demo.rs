use anyhow::{Context, bail};
use clap::{Args, Parser, Subcommand};
use kd_a11y::{
    Accessibility, Action, InputMonitor, NameMatch, Node, Query, SnapshotOptions, WindowTarget,
    list_windows, permissions,
};
use std::time::{Duration, Instant};

#[derive(Parser)]
#[command(about = "Inspect desktop windows, accessibility controls, and hardware input")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Print top-level application windows.
    Windows,
    /// Print the foreground window's accessibility tree.
    Tree(TreeArgs),
    /// Find controls in a bounded tree.
    Find(FindArgs),
    /// Invoke one uniquely matched control without moving the pointer.
    Invoke(FindArgs),
    /// Print hardware input only; use --seconds for a finite observation.
    WatchInput {
        #[arg(long)]
        seconds: Option<u64>,
    },
}

#[derive(Args)]
struct TreeArgs {
    /// Choose the unique window whose title contains this text.
    #[arg(long)]
    window: Option<String>,
    #[arg(long, default_value_t = 12)]
    depth: usize,
    #[arg(long, default_value_t = 2000)]
    max_nodes: usize,
}

#[derive(Args)]
struct FindArgs {
    #[command(flatten)]
    tree: TreeArgs,
    /// Accessible name (exact unless --contains is given).
    #[arg(long)]
    name: String,
    #[arg(long)]
    contains: bool,
    #[arg(long)]
    role: Option<String>,
    #[arg(long)]
    automation_id: Option<String>,
}

fn target(args: &TreeArgs) -> anyhow::Result<WindowTarget> {
    let Some(title) = &args.window else {
        return Ok(WindowTarget::Foreground);
    };
    let windows: Vec<_> = list_windows()?
        .into_iter()
        .filter(|w| w.title.contains(title))
        .collect();
    match windows.as_slice() {
        [window] => Ok(WindowTarget::Window(window.id)),
        [] => {
            bail!("no window title contains the requested text (check screen-recording permission)")
        }
        _ => bail!("multiple windows match; use a more specific title"),
    }
}

fn snapshot(client: &Accessibility, args: &TreeArgs) -> anyhow::Result<kd_a11y::Snapshot> {
    Ok(client.snapshot(
        target(args)?,
        SnapshotOptions {
            max_depth: args.depth,
            max_nodes: args.max_nodes,
        },
    )?)
}

fn print_node(node: &Node, depth: usize) {
    println!(
        "{}{} {:?} id={:?} value={:?} state={:?} bounds={:?}",
        "  ".repeat(depth),
        node.role,
        node.name,
        node.automation_id,
        node.value,
        node.state,
        node.bounds
    );
    for child in &node.children {
        print_node(child, depth + 1);
    }
}

fn main() -> anyhow::Result<()> {
    let command = Cli::parse().command;
    eprintln!("permissions: {:?}", permissions());
    match command {
        Command::Windows => {
            for window in list_windows()? {
                println!("{window:?}");
            }
        }
        Command::Tree(args) => {
            let client = Accessibility::new()?;
            let tree = snapshot(&client, &args)?;
            println!("window={:?} truncated={}", tree.window, tree.truncated);
            print_node(&tree.root, 0);
        }
        Command::Find(args) => run_find(args, false)?,
        Command::Invoke(args) => run_find(args, true)?,
        Command::WatchInput { seconds } => {
            let monitor = InputMonitor::start()?;
            eprintln!("mode: {:?}", monitor.mode());
            let started = Instant::now();
            while seconds.is_none_or(|seconds| started.elapsed() < Duration::from_secs(seconds)) {
                if let Ok(event) = monitor.recv_timeout(Duration::from_millis(100)) {
                    println!("{:?} {:?}", event.time, event.kind);
                }
                if !monitor.is_active() {
                    bail!("input listener stopped: {:?}", monitor.statistics().failure);
                }
            }
            eprintln!("statistics: {:?}", monitor.statistics());
        }
    }
    Ok(())
}

fn run_find(args: FindArgs, invoke: bool) -> anyhow::Result<()> {
    let client = Accessibility::new()?;
    let tree = snapshot(&client, &args.tree)?;
    let query = Query {
        name: Some(if args.contains {
            NameMatch::Contains(args.name)
        } else {
            NameMatch::Exact(args.name)
        }),
        role: args.role,
        automation_id: args.automation_id,
    };
    let nodes: Vec<_> = tree.find(&query).collect();
    if invoke {
        if tree.truncated {
            bail!("tree is truncated; increase --depth or --max-nodes before invoking");
        }
        if nodes.len() != 1 {
            bail!(
                "invoke requires exactly one match; found {} (truncated={})",
                nodes.len(),
                tree.truncated
            );
        }
        client
            .perform(nodes[0].id, Action::Invoke)
            .context("invoking control")?;
        println!("invoked {:?}", nodes[0].name);
    } else {
        for node in nodes {
            print_node(node, 0);
        }
        eprintln!("truncated={}", tree.truncated);
    }
    Ok(())
}
