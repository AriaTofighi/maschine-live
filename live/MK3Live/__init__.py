__version__ = "0.2"

def create_instance(c_instance):
    from .surface import HardwareBench
    return HardwareBench(c_instance)
