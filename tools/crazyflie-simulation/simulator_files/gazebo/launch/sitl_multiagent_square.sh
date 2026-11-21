#!/bin/bash
set -e
children=()
cleanup() {
    for pid in "${children[@]}"; do kill "$pid" 2>/dev/null || true; done
    # Gazebo can keep running after TERM. Bound shutdown to this launch's children.
    if (( ${#children[@]} )); then
        for attempt in {1..30}; do
            [[ -n $(jobs -pr) ]] || break
            sleep 0.1
        done
        kill -KILL "${children[@]}" 2>/dev/null || true
    fi
    wait || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

spawn_model() {
    local model=$1 id=$2 x=$3 y=$4
    local working_dir="$build_path/$id" sdf="/tmp/${model}_${id}.sdf" reply
    python3 "$SCRIPT_DIR/jinja_gen.py" \
        "$SCRIPT_DIR/../models/$model/model.sdf.jinja" "$SCRIPT_DIR/.." \
        --cffirm_udp_port "$((19950 + id))" --cflib_udp_port "$((19850 + id))" \
        --cf_id "$id" --cf_name cf --output-file "$sdf"

    echo "Spawning ${model}_${id} at $x $y"
    local request="sdf_filename: \"$sdf\", pose: {position: {x: $x, y: $y, z: 0.05}}, name: \"${model}_${id}\", allow_renaming: false"
    if ! reply=$(gz service -s "/world/$world/create" --reqtype gz.msgs.EntityFactory \
        --reptype gz.msgs.Boolean --timeout 5000 --req "$request") ||
        ! grep -Eq '^[[:space:]]*data: true[[:space:]]*$' <<< "$reply"; then
        echo "Gazebo failed to create drone $id in world $world: $reply" >&2
        exit 1
    fi

    mkdir -p "$working_dir"
    echo "starting instance $id in $working_dir"
    (cd "$working_dir" && exec "$build_path/cf2" "$((19950 + id))" > out.log 2> error.log) &
    children+=("$!")
}

if [ "$1" == "-h" ] || [ "$1" == "--help" ]
then
	echo "Description: This script is used to spawn multiple vehicles in gazebo in a square formation."
	echo "Usage: $0 [-n <num_vehicles>] [-m <vehicle_model>] [-w <world>]"
	exit 1
fi

while getopts n:m:w: option
do
	case "${option}"
	in
		n) NUM_VEHICLES=${OPTARG};;
		m) VEHICLE_MODEL=${OPTARG};;
		w) WORLD=${OPTARG};;
	esac
done

num_vehicles=${NUM_VEHICLES:=3}
world=${WORLD:=crazysim_default}
target=${TARGET:=cf2}
vehicle_model=${VEHICLE_MODEL:="crazyflie"}
export CF2_SIM_MODEL=gz_${vehicle_model}

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
src_path="$SCRIPT_DIR/../../../../.."

build_path=${src_path}/sitl_make/build

source ${src_path}/tools/crazyflie-simulation/simulator_files/gazebo/launch/setup_gz.bash ${src_path} ${build_path}

case "$vehicle_model" in
    crazyflie|crazyflie_thrust_upgrade) ;;
    *) echo "Unsupported Gazebo model: $vehicle_model" >&2; exit 1 ;;
esac
echo "Starting gazebo"
gz sim -s -r ${src_path}/tools/crazyflie-simulation/simulator_files/gazebo/worlds/${world}.sdf -v 3 &
server_pid=$!
children+=("$server_pid")
deadline=$((SECONDS + 30))
until timeout 8 gz service -l | grep -Fxq "/world/$world/create"; do
    if ! kill -0 "$server_pid" 2>/dev/null || (( SECONDS >= deadline )); then
        echo "Gazebo world $world did not provide its create service." >&2
        exit 1
    fi
    sleep 0.25
done

if [ $num_vehicles -gt 255 ]
then
	echo "Tried spawning $num_vehicles vehicles. The maximum number of supported vehicles is 255"
	exit 1
fi
n=0
while [ $n -lt $num_vehicles ]; do
	denom=$(python3 -c "from math import ceil, sqrt; print(ceil(sqrt($num_vehicles)))")
	x_cord=$(($n%$denom))
	y_cord=$(($n/$denom - ($n%$denom)/$denom))
	spawn_model ${vehicle_model} $(($n)) $x_cord $y_cord
	n=$(($n + 1))
done



echo "Starting gazebo gui"
#gdb ruby
gz sim -g &
children+=("$!")
wait "$!"
