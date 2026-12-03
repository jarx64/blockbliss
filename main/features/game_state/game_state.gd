class_name GameState
## Shared game data. Anyone may READ any field, but each field has exactly one
## owner that WRITES it. To change a field you don't own, call a method on its owner.
## (Exception: initialize() resets everything; called by GameContext on new game.)

enum GAME_STATUS { NOT_STARTED, ACTIVE, PAUSED, LOST }

# --- Tuning (never written at runtime) ---
var gravity: float = 0.5 # seconds per tile drop

# --- Owned by GameController ---
var status: GAME_STATUS = GAME_STATUS.NOT_STARTED
var last_status: GAME_STATUS = GAME_STATUS.NOT_STARTED
var active_time: float
var last_drop_time: float
var speed_up: bool = false

# --- Owned by GridController ---
# grid is an array of tiles with 0 representing empty higher values representing colored blocks
var grid: Array[int]
var current_active_shape: Shape
var next_active_shape: Shape
var last_slide_time: float

# --- Owned by ScoreController ---
var score: int

var difficulty_coefficient: float:
	get: return 1 + (active_time / GameConstants.DIFFICULTY_RAMP) 

var total_gravity: float:
	get:
		if speed_up:
			return gravity / difficulty_coefficient / GameConstants.TILE_DROP_SPEEDUP
		return gravity / difficulty_coefficient
		
func initialize() -> void:
	active_time = 0
	last_drop_time = 0
	current_active_shape = null
	next_active_shape = null
	grid.resize(GameConstants.TILE_COUNT)
	grid.fill(GameConstants.TILE.NONE)
