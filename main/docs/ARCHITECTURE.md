# Architecture Guide — Godot 4 .NET (C#)

How to structure a Godot 4 .NET project so that:

- every dependency is **explicit** (no hidden globals),
- game rules are **testable without the engine**,
- every piece of state has **exactly one owner**,
- and code for one feature lives **in one place**.

> **How to use this document**
> - **Developers:** read §1–§3 for the big picture, then the section you need. Code samples are minimal but complete enough to copy.
> - **AI coding agents:** the numbered rules (**R1**, **R2**, …) are the contract. Follow them when writing code, and use the checklists in §11 when adding a feature or reviewing a change. **MUST** = never break it. **SHOULD** = break it only with a stated reason. **MAY** = optional.
>
> The examples use a neutral "inventory + score" feature only to show the shapes. Replace the names with your own features.

---

## 1. The idea in one picture

```
Godot side  (MyGame.csproj)                     Core  (MyGame.Core.csproj — no Godot reference)
───────────────────────────                     ───────────────────────────────────────────────
RootContext            app lifetime: shared services, scene switching
 └─ SceneContext       scene lifetime: creates + wires everything below

Input ──► Controller (Node) ──calls─────────────►  Logic ──writes──►  State
                                                     │                  │
View (Node) ◄──────────────── C# events ─────────────┘                  │
View (Node) ◄──────────────── reads (get-only) ─────────────────────────┘
```

Six ideas carry the whole design:

1. **Composition roots, no globals.** One `RootContext` builds app-wide services. Each scene has a context that builds its own objects. Nobody else creates long-lived objects or finds them through globals.
2. **Phased startup.** Contexts *compose* (create and inject) → *wire* (connect events) → *start*. Startup order is code you can read, not an accident of the node tree.
3. **A pure Core.** Rules and state live in a plain .NET project that cannot reference Godot. The compiler keeps it engine-free, so it is tested with plain `dotnet test`.
4. **One writer per field.** Anyone may read state. Only its owning Logic class writes it.
5. **Calls go down, events go up.** Parents call children directly. Children announce things through C# events. Contexts connect the two.
6. **Feature folders.** Everything for one feature (scenes, scripts, resources, art) sits together.

---

## 2. Project layout

```
my-game/
├─ project.godot
├─ MyGame.csproj          # Godot.NET.Sdk — everything that touches the engine
├─ MyGame.sln             # contains all three projects
├─ app/                   # RootContext, AppServices, main scene
├─ features/
│  └─ <feature>/          # contexts, controllers, views, services, .tscn, resources, art for ONE feature
│     └─ content/         # .tres data files for this feature
├─ shared/                # OPTIONAL: theme, tiny helpers used by 3+ features
├─ test/                  # engine tests (gdUnit4Net), compiled only in Debug
├─ core/                  # contains .gdignore — MyGame.Core.csproj (plain .NET, no Godot)
│  └─ <Feature>/          # same feature names as features/: state, logic, definitions
└─ core_tests/            # contains .gdignore — MyGame.Core.Tests.csproj (xUnit + NSubstitute)
```

- **R1 — MUST** group code by feature. The Godot side lives in `features/<feature>/` and its rules and state live in `core/<Feature>/`, using the same feature name on both sides. Don't create type-based top-level folders (`scripts/`, `scenes/`, `art/`).
- **R2 — MUST** keep `core/` free of Godot. No `using Godot;`, and no package or project reference to GodotSharp. The separate `.csproj` makes the compiler enforce this.
- **R3 — MUST** declare every class that derives from a Godot type as `partial`. Turn on `<Nullable>enable</Nullable>` in all projects. Initialize fields that are injected later with `= null!`.

### Setup

```bash
dotnet new classlib -o core -n MyGame.Core
dotnet new xunit    -o core_tests -n MyGame.Core.Tests
dotnet add core_tests reference core/MyGame.Core.csproj
dotnet add core_tests package NSubstitute
dotnet sln MyGame.sln add core/MyGame.Core.csproj core_tests/MyGame.Core.Tests.csproj
touch core/.gdignore core_tests/.gdignore      # keep the Godot editor from scanning them
```

`MyGame.csproj` (the Godot project). The Godot SDK compiles every `*.cs` below the project folder, so the other projects' folders must be excluded:

```xml
<Project Sdk="Godot.NET.Sdk/4.x.y">                 <!-- your Godot version -->
  <PropertyGroup>
    <TargetFramework>net8.0</TargetFramework>       <!-- keep what Godot generated -->
    <Nullable>enable</Nullable>
  </PropertyGroup>

  <ItemGroup>
    <Compile Remove="core/**;core_tests/**" />
    <ProjectReference Include="core/MyGame.Core.csproj" />
  </ItemGroup>

  <!-- Engine tests: only in Debug, so exports (ExportDebug/ExportRelease) never ship them -->
  <ItemGroup Condition="'$(Configuration)' == 'Debug'">
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="x.y.z" />
    <PackageReference Include="gdUnit4.api" Version="x.y.z" />
    <PackageReference Include="gdUnit4.test.adapter" Version="x.y.z" />
  </ItemGroup>
  <ItemGroup Condition="'$(Configuration)' != 'Debug'">
    <Compile Remove="test/**" />
  </ItemGroup>
</Project>
```

`core/MyGame.Core.csproj` must use the same `TargetFramework` and let the test project see `internal` members (§5):

```xml
<ItemGroup>
  <InternalsVisibleTo Include="MyGame.Core.Tests" />
</ItemGroup>
```

---

## 3. Roles

Every class has exactly one of these roles. The suffix in its name tells you which.

| Role | Suffix | Lives in | Is a | Does | Must not |
|---|---|---|---|---|---|
| **Context** | `*Context` | `app/`, `features/` | Node | Creates objects, injects their dependencies, wires events, starts things | Contain rules |
| **State** | `*State` | `core/` | plain class | Holds data, plus derived read-only values | Contain behavior that changes other objects |
| **Logic** | `*Logic` | `core/` | plain class | Owns a section of State; enforces rules; raises events | Know about Godot, Views, or Controllers |
| **Controller** | `*Controller` | `features/` | Node | Turns engine input and time into Logic calls (thin) | Contain rules; reference Views |
| **View** | `*View` | `features/` | Node / Control | Shows state; turns UI input into `*Requested` events | Write state; call Logic methods that change state |
| **Service** | `*Service` + `I*Service` | `features/` or `app/` | Node or class | Cross-cutting engine work (audio, saving, platform) | Contain game rules |
| **Content** | `*Resource` → `*Definition` | `features/<f>/content` → `core/` | Resource → record | Designer-editable data, converted for Core | Be referenced from Core |

---

## 4. Composition roots and lifecycle

### 4.1 Root context and app services

```csharp
// app/AppServices.cs — what lives for the whole app. Only contexts receive this.
public sealed record AppServices(IAudioService Audio, SessionStateHolder Session, ISaveStore Saves);
```

```csharp
// app/RootContext.cs — the main scene's script
using Godot;

public partial class RootContext : Node
{
    [Export] private PackedScene _menuScene = null!;
    [Export] private PackedScene _gameplayScene = null!;
    [Export] private PackedScene _audioServiceScene = null!;

    private AppServices _services = null!;
    private Node? _currentScene;

    public override void _Ready()
    {
        var audio = _audioServiceScene.Instantiate<AudioService>();
        AddChild(audio);

        _services = new AppServices(
            Audio: audio,
            Session: new SessionStateHolder(),
            Saves: new FileSaveStore("user://save.json"));

        GoToMenu();
    }

    private void GoToMenu() => SwitchTo<MenuContext>(_menuScene, menu =>
    {
        menu.StartRequested += GoToGameplay;
        menu.QuitRequested += () => GetTree().Quit();
    });

    private void GoToGameplay() => SwitchTo<GameplayContext>(_gameplayScene, game =>
    {
        game.SessionEnded += GoToMenu;
    });

    private void SwitchTo<T>(PackedScene scene, Action<T> listen) where T : Node, ISceneContext
    {
        _currentScene?.QueueFree();
        var context = scene.Instantiate<T>();
        AddChild(context);          // children's _Ready runs here — before they have dependencies (R9)
        context.Compose(_services);
        context.Wire();
        listen(context);            // the root listens only to scene-changing events
        context.Start();
        _currentScene = context;
    }
}
```

### 4.2 Scene contexts

```csharp
// app/ISceneContext.cs
public interface ISceneContext
{
    void Compose(AppServices app);  // 1. create scene-lifetime objects and give each its dependencies
    void Wire();                    // 2. connect events between them — the "map" of the scene
    void Start();                   // 3. begin running
}
```

```csharp
// features/gameplay/GameplayContext.cs
using Godot;
using MyGame.Core.Inventory;
using MyGame.Core.Scoring;
using MyGame.Core.Session;

public partial class GameplayContext : Node, ISceneContext
{
    public event Action? SessionEnded;

    // Children authored in this scene, assigned in the inspector
    [Export] private GameplayController _controller = null!;
    [Export] private ScoreView _scoreView = null!;
    [Export] private InventoryView _inventoryView = null!;
    [Export] private ItemCatalogResource _catalog = null!;

    private AppServices _app = null!;
    private FlowLogic _flow = null!;
    private InventoryLogic _inventory = null!;
    private ScoringLogic _scoring = null!;

    public void Compose(AppServices app)
    {
        _app = app;

        // Plain classes: constructor injection
        _flow = new FlowLogic(app.Session);
        _inventory = new InventoryLogic(app.Session, _catalog.ToDefinitions());
        _scoring = new ScoringLogic(app.Session);

        // Nodes: Bind(...) injection
        _controller.Bind(_flow, _inventory);
        _inventoryView.Bind(app.Session);
    }

    public void Wire()
    {
        _inventory.ScoreEarned  += _scoring.Add;               // logic → logic
        _inventory.ItemAdded    += _ => _app.Audio.Play(SoundId.Pickup);  // logic → service
        _scoring.ScoreChanged   += _scoreView.ShowScore;       // logic → view
        _controller.FrameUpdated += _inventoryView.Refresh;    // controller → view
        _inventoryView.UseRequested += _inventory.Use;         // view → logic (a request)
        _flow.SessionLost       += () => SessionEnded?.Invoke(); // passed up to RootContext
    }

    public void Start()
    {
        _app.Session.StartNew();
        _flow.Begin();
        _controller.Start();
    }
}
```

- **R4 — MUST NOT** use autoloads, static mutable fields, static event buses, or service locators. Constants (`const`, `static readonly` values) are fine.
- **R5 — MUST** create long-lived objects and wire them together only in contexts. Use one `RootContext` for the app lifetime and one context per scene for the scene lifetime. A large scene MAY have sub-contexts, such as an overlay context that composes its own views.
- **R6 — MUST** put each object in the *shortest-lived* context that still covers everyone who uses it. Something used by two scenes belongs in `AppServices`. Something used by one scene belongs in that scene's context.
- **R7 — MUST** inject dependencies as follows:
  - plain classes → constructor parameters;
  - Nodes → a `Bind(...)` method;
  - child nodes authored in the same scene → `[Export]` fields.

  Never use `GetNode("../..")` to reach outside your own scene, and never look objects up through `GetTree().Root`.
- **R8 — MUST** pass each class only the dependencies it uses. `AppServices` goes to contexts only. Passing it further turns it into a service locator.

### 4.3 The `_Ready` trap

`AddChild` runs `_Ready` on the whole subtree *before* `Compose` hands out dependencies.

- **R9 — MUST NOT** use injected dependencies in `_Ready`. Real work begins in `Start()`. A Node that processes every frame calls `SetProcess(false)` in `_Ready` and `SetProcess(true)` in `Start()`.

### 4.4 Teardown

When a scene is freed, its objects are garbage-collected together, so subscriptions *inside* a scene need no cleanup. The danger is a subscription to a **longer-lived** publisher, such as an app service. That publisher keeps a reference to the freed Node and later calls into it, which throws `ObjectDisposedException`.

- **R10 — MUST** unsubscribe in `_ExitTree` from any publisher that outlives the subscriber. Subscribe those handlers as named methods, not lambdas, so they can be removed:

```csharp
public override void _EnterTree() => _settings.Changed += Refresh;   // ISettings lives for the whole app
public override void _ExitTree()  => _settings.Changed -= Refresh;
```

---

## 5. State and ownership

```csharp
// core/Session/SessionState.cs
namespace MyGame.Core.Session;

public enum SessionStatus { NotStarted, Running, Paused, Lost }

/// Anyone may READ. Only the owner named in each section WRITES.
/// Setters are `internal`, so the Godot assembly cannot write at all.
public sealed class SessionState
{
    // --- Owned by FlowLogic ---
    public SessionStatus Status { get; internal set; }
    public double ElapsedSeconds { get; internal set; }

    // --- Owned by InventoryLogic ---
    internal List<ItemId> ItemList { get; } = new();
    public IReadOnlyList<ItemId> Items => ItemList;

    // --- Owned by ScoringLogic ---
    public int Score { get; internal set; }
}

/// App-lifetime holder: carries the session across scene changes (e.g. the final score into a results screen).
public sealed class SessionStateHolder
{
    public SessionState? Current { get; private set; }
    public void StartNew() => Current = new SessionState();
    public void Clear() => Current = null;
}
```

- **R11 — MUST** keep session data in `*State` classes in Core. Any class may read it.
- **R12 — MUST** give every state field exactly one owning Logic class, marked with a `// --- Owned by X ---` section comment. Code that needs to change a field it doesn't own calls a method on the owner.
- **R13 — MUST** declare state setters `internal set`, and expose collections as `IReadOnly*` views over an `internal` mutable list or dictionary. This lets the compiler block every write from the Godot side. Inside Core, R12 is enforced by convention and code review.
- **R14 — MUST** carry data between scenes through an app-lifetime holder such as `SessionStateHolder`, never through statics.
- **R15 — SHOULD** split a state class into one sub-state per owner (`state.Inventory.Items`, `state.Flow.Status`) once it passes about 20 fields, or once two features keep editing the same section.

---

## 6. Communication

```csharp
// core/Inventory/InventoryLogic.cs
namespace MyGame.Core.Inventory;

public readonly record struct ItemId(string Value);
public sealed record ItemDefinition(ItemId Id, int ScoreValue);

public sealed class InventoryLogic
{
    public const int Capacity = 20;

    public event Action<ItemId>? ItemAdded;     // a fact: past tense
    public event Action<int>? ScoreEarned;      // a fact another owner reacts to

    private readonly SessionStateHolder _session;
    private readonly IReadOnlyDictionary<ItemId, ItemDefinition> _catalog;

    public InventoryLogic(SessionStateHolder session, IReadOnlyDictionary<ItemId, ItemDefinition> catalog)
    {
        _session = session;
        _catalog = catalog;
    }

    private SessionState State => _session.Current ?? throw new InvalidOperationException("No active session.");

    public bool CanAdd(ItemId id) => State.Items.Count < Capacity && _catalog.ContainsKey(id);

    public void Add(ItemId id)
    {
        if (!CanAdd(id)) return;
        State.ItemList.Add(id);
        ItemAdded?.Invoke(id);
        ScoreEarned?.Invoke(_catalog[id].ScoreValue);
    }

    public void Use(ItemId id) { /* ... */ }
}
```

- **R16 — MUST** send communication **down** as direct method calls on injected references, and **up or sideways** as C# events (`public event Action<T>? Name;`). A publisher never knows who listens.
- **R17 — MUST** do cross-object wiring only in a context's `Wire()`. Reading `Wire()` should tell you everything the scene does in response to events.
- **R18 — MUST** use C# events between your own classes. Use Godot `[Signal]` only when the editor or GDScript must connect to it. Built-in Godot signals are used through their C# events (`button.Pressed += OnPressed;`).
- **R19 — MUST** respect these dependency directions:
  - Logic → nothing outside Core.
  - Controller → Logic (never Views).
  - View → read-only State and its own child nodes. A View asks for changes by raising `*Requested` events; it never calls Logic methods that change state.
  - Context → anything in its scene.
- **R20 — SHOULD** name events by kind. Facts use the past tense (`ItemAdded`, `ScoreChanged`). Requests end in `Requested` (`QuitRequested`, `UseRequested`).
- **R21 — SHOULD** have Logic raise domain events rather than call audio, VFX, or camera code. The context maps events to effects. Define a Core interface (a "port") only for things Logic must *ask* or *persist*: `IRandom`, `IClock`, `ISaveStore`. The Godot side implements these ports.

---

## 7. The frame loop

```csharp
// features/gameplay/GameplayController.cs
using Godot;
using MyGame.Core.Inventory;
using MyGame.Core.Session;

public partial class GameplayController : Node
{
    public event Action? FrameUpdated;

    private FlowLogic _flow = null!;
    private InventoryLogic _inventory = null!;

    public override void _Ready() => SetProcess(false);       // R9

    public void Bind(FlowLogic flow, InventoryLogic inventory)
    {
        _flow = flow;
        _inventory = inventory;
    }

    public void Start() => SetProcess(true);

    public override void _Process(double delta)
    {
        if (Input.IsActionJustPressed("pause")) _flow.TogglePause();
        if (!_flow.IsRunning) return;

        _flow.Tick(delta);
        // translate more input into Logic calls here — no rules

        FrameUpdated?.Invoke();                                // views refresh after logic, every time
    }
}
```

Each frame flows one way: **input → Controller → Logic → State → events → View**.

- **R22 — MUST** run per-frame game logic from one Controller (per scene or per subsystem). It calls Logic first, then raises `FrameUpdated`. Never rely on node-tree order between different `_Process` methods to get "logic first, drawing second".
- **R23 — MUST NOT** let Logic read `Input`, `Time`, or global randomness. Pass in `delta` and the player's decisions as arguments, and inject `IRandom` or `IClock` when needed. This keeps Logic deterministic and testable.

---

## 8. Content (data-driven design)

```csharp
// features/inventory/ItemResource.cs
using Godot;
using MyGame.Core.Inventory;

[GlobalClass]
public partial class ItemResource : Resource
{
    [Export] public string Id { get; set; } = "";
    [Export] public int ScoreValue { get; set; }

    public ItemDefinition ToDefinition() => new(new ItemId(Id), ScoreValue);
}

[GlobalClass]
public partial class ItemCatalogResource : Resource
{
    [Export] public Godot.Collections.Array<ItemResource> Items { get; set; } = new();

    public IReadOnlyDictionary<ItemId, ItemDefinition> ToDefinitions() =>
        Items.Select(i => i.ToDefinition()).ToDictionary(d => d.Id);
}
```

- **R24 — SHOULD** keep anything a designer may tune (items, enemy stats, levels, audio clips, colors) in `[GlobalClass]` Resources under `features/<feature>/content/`, not in code.
- **R25 — MUST** convert Resources into immutable Core `*Definition` records at the boundary (a `ToDefinition()` method, called by the context). Core never sees a `Resource`.
- **R26 — SHOULD** keep fixed rules constants as `const` values on the Logic class or a static `*Config` class in Core.

---

## 9. Testing (two layers)

| Layer | Tool | Tests what | Runs |
|---|---|---|---|
| Core | xUnit + NSubstitute | Logic rules, State changes, events raised | `dotnet test core_tests` — no engine, milliseconds |
| Engine | gdUnit4Net | Views (formatting, show/hide), Controllers (input → calls), Contexts (scene composes and wires) | `dotnet test MyGame.csproj` with `GODOT_BIN` set (see gdUnit4Net docs) |

**Core test:**

```csharp
// core_tests/Inventory/InventoryLogicTests.cs
using MyGame.Core.Inventory;
using MyGame.Core.Session;

public class InventoryLogicTests
{
    private static readonly ItemId Coin = new("coin");

    private static (InventoryLogic logic, SessionStateHolder session) Create()
    {
        var session = new SessionStateHolder();
        session.StartNew();
        var catalog = new Dictionary<ItemId, ItemDefinition> { [Coin] = new(Coin, ScoreValue: 10) };
        return (new InventoryLogic(session, catalog), session);
    }

    [Fact]
    public void Add_KnownItem_StoresItAndEarnsScore()
    {
        var (logic, session) = Create();
        int? earned = null;
        logic.ScoreEarned += s => earned = s;

        logic.Add(Coin);

        Assert.Equal(new[] { Coin }, session.Current!.Items);
        Assert.Equal(10, earned);
    }

    [Fact]
    public void Add_UnknownItem_DoesNothing()
    {
        var (logic, session) = Create();
        logic.Add(new ItemId("nope"));
        Assert.Empty(session.Current!.Items);
    }
}
```

Fake a port with NSubstitute: `var saves = Substitute.For<ISaveStore>(); saves.Load().Returns(savedData);`

**Engine test** (gdUnit4Net v5 API; check its docs if names have changed):

```csharp
// test/features/score/ScoreViewTest.cs
using GdUnit4;
using Godot;
using static GdUnit4.Assertions;

[TestSuite]
public class ScoreViewTest
{
    [TestCase, RequireGodotRuntime]
    public void ShowScore_PadsToEightDigits()
    {
        var runner = ISceneRunner.Load("res://features/score/score_view.tscn");
        var view = (ScoreView)runner.Scene();

        view.ShowScore(42);

        AssertThat(view.GetNode<Label>("Label").Text).IsEqual("00000042");
    }
}
```

- **R27 — MUST** give every Logic class xUnit tests covering its rules and the events it raises.
- **R28 — SHOULD** give a Node a gdUnit4Net test when it does more than pass values through (formatting, show/hide logic, input mapping). SHOULD have one smoke test per scene context asserting that it composes, wires, and starts without errors.
- **R29 — SHOULD** name tests `Method_Condition_ExpectedResult` and lay them out as Arrange / Act / Assert.
- **R30 — MUST NOT** put a rule on the Godot side just because it is hard to test in Core. Move the rule into Core and pass in what it needs.

---

## 10. Why this design pays off

- **Every dependency is visible.** A class's constructor or `Bind(...)` lists everything it needs, so there are no surprises from globals or autoload order.
- **Fast, trustworthy tests.** The rules live in a project that cannot touch the engine, so they're tested in milliseconds by plain `dotnet test`, with no window, scene, or audio.
- **Startup order you can read.** Compose → Wire → Start is code, not node-tree order.
- **Clean scene changes.** Scene-lifetime objects die with their scene, and app-lifetime objects are few and listed in `AppServices`.
- **Safe state.** The compiler blocks writes to state from the Godot side, and section comments name the one owner inside Core.
- **Additive features.** A new reaction to an event is one line in `Wire()`, and the publisher doesn't change.
- **Designer-friendly.** Tunable data lives in Resources edited in the inspector.

The cost is more upfront setup than "autoload + `GetNode`" scripts: three projects, a `Bind` method on most Nodes, and a `Wire()` method in each context. That pays off from the first refactor or bug hunt onward.

---

## 11. Checklists

### Adding a feature

1. Choose a name and create `core/<Feature>/` and `features/<feature>/` (R1).
2. **State:** add the fields under a new `// --- Owned by <Feature>Logic ---` section (R12, R13), or create a sub-state class (R15).
3. **Logic:** write a plain class with constructor dependencies, methods that change its own section, and fact events (R16, R20, R21, R23).
4. **Core tests:** write xUnit tests for every rule and event (R27).
5. **Content:** if the feature is data-driven, add `*Resource` classes with `ToDefinition()` (R24, R25).
6. **Godot side:** add a Controller if the feature needs per-frame input or time, and Views for display. Give each a `Bind(...)` and do no work in `_Ready` (R7, R9, R19).
7. **Compose:** create the objects in the shortest-lived context that covers all users (R6). Bind them in `Compose`, connect them in `Wire` (R17), and start them in `Start`.
8. **Scene changes:** expose an event to `RootContext` only if the feature changes scenes.
9. **Engine tests:** test the non-trivial Nodes (R28).
10. Run the review checklist below.

### Review checklist (each answer should be "yes")

- [ ] Does `core/` compile with no Godot reference? (R2)
- [ ] Is every new state field in exactly one owner section, with an `internal` setter? (R12, R13)
- [ ] Is every long-lived object created in a context, with no `new`/`Instantiate` of services inside Logic, Controllers, or Views? (R5)
- [ ] Are all dependencies injected through a constructor, `Bind(...)`, or `[Export]`, with no `GetNode("../..")`, root lookups, autoloads, or statics? (R4, R7)
- [ ] Does nothing use dependencies in `_Ready`? (R9)
- [ ] Is all cross-object wiring in `Wire()`? (R17)
- [ ] Do dependency directions hold: Logic → Core only, Controller ↛ View, View ↛ Logic changes? (R19)
- [ ] Is every subscription to a longer-lived publisher removed in `_ExitTree`? (R10)
- [ ] Is Logic free of `Input`, `Time`, and global random? (R23)
- [ ] Do the new rules have xUnit tests? (R27)

---

## 12. Anti-patterns

| You see | Why it hurts | Do instead |
|---|---|---|
| Autoload `GameManager` / static `Instance` | Hidden dependencies, order bugs, untestable | A service built by `RootContext`, passed in (R4) |
| `GetNode("../../UI/Score")` | Breaks when the scene tree changes | `[Export]` for own children; context wiring otherwise (R7) |
| Logic calls `_view.Refresh()` | Rules now depend on presentation | Logic raises an event; the context connects it to the view (R19) |
| Two classes write the same field | Unclear cause of bugs | Owner method; others call it (R12) |
| `_Ready` uses an injected service | `NullReferenceException` at startup | Move the work to `Start()` (R9) |
| Scene node subscribes to an app service, never unsubscribes | `ObjectDisposedException` after a scene change | Unsubscribe in `_ExitTree` (R10) |
| `AppServices` passed into Logic or Views | Service locator; dependencies hidden again | Pass only the specific dependencies (R8) |
| Static event bus | Anyone talks to anyone; the wiring is invisible | Events plus `Wire()` in the context (R4, R17) |
| A rule lives in a Controller "because it needs Input" | Untestable rule | The Controller passes the input as an argument to Logic (R23, R30) |
| `if (item.Id == "sword") damage = 12;` | Data hard-coded in code | A Resource with a `Damage` field (R24) |

---

## 13. Scaling

- **Prototype or game-jam size:** one scene context and one `SessionState` are enough, and `core/` may hold only a few Logic classes. Keep R2, R4, R9, and R12 even here. They cost almost nothing and are the hardest to add later.
- **Growing:** split `SessionState` into per-owner sub-states (R15). Give big UI areas their own sub-context. Introduce a port the first time Logic needs randomness, time, or persistence.
- **Large:** one Core project per major area (`MyGame.Core.Combat`, `MyGame.Core.Economy`) if build times or boundaries call for it. The rules above stay the same.
